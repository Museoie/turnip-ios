import AVFoundation
import Foundation
import Photos
import PhotosUI
import UIKit

/// Backs Home: Photos authorization, the video `PHAsset` list, and turning a tapped tile into a
/// `SelectedVideo` pushed onto the navigation path.
@MainActor
final class VideoLibraryViewModel: ObservableObject {
    /// A tile tap in progress. `downloadProgress` is nil until PhotoKit reports the first iCloud
    /// progress callback — local assets resolve without ever setting it — and returns to nil when
    /// the composition-export phase starts, so both progress surfaces fall back to their
    /// indeterminate "Preparing video…" state for a phase that isn't a download. The phase is
    /// monotonic: once `.exporting` has landed, `isExporting` stays set and later `.downloading`
    /// events are dropped (see `apply(_:)`).
    struct Resolution: Equatable {
        let assetIdentifier: String
        var downloadProgress: Double?
        /// Set once the composition-export phase starts. Guards against a `.downloading` event
        /// arriving *after* `.exporting`: PhotoKit can report download progress for the export
        /// request itself — the same `PHVideoRequestOptions` carries its progress handler into
        /// `requestExportSession` — and the per-event `Task { @MainActor in }` hop has no
        /// ordering guarantee, so without this the banner could flip back to
        /// "Downloading from iCloud…" for the rest of the export.
        var isExporting = false

        /// Applies one progress event, keeping the phase monotonic: `.exporting` maps to nil —
        /// the determinate download bar must not linger at 100% through the composition export —
        /// and wins over any `.downloading` tick that arrives later, whichever order the `Task`
        /// hops land in. Nil is the state both progress surfaces already render as indeterminate
        /// "Preparing video…".
        mutating func apply(_ progress: ResolutionProgress) {
            switch progress {
            case .exporting:
                isExporting = true
                downloadProgress = nil
            case .downloading(let fraction) where !isExporting:
                downloadProgress = fraction
            case .downloading:
                break
            }
        }
    }

    /// How many assets to materialize per page. The grid only ever holds a prefix of the fetch
    /// result, so a library with thousands of videos costs the same on first load as one with 60.
    static let pageSize = 60
    /// Start loading the next page when the user is this many tiles from the end of the loaded
    /// prefix — a bit more than one screen at 3 columns, so the grid never visibly runs out.
    static let loadMoreThreshold = 18

    @Published private(set) var authorization: PhotoLibraryAuthorization
    /// The active gallery filter. Read by `reload()` to build the fetch, and by
    /// `GalleryFilterButton` to show which row is checked.
    @Published private(set) var filter: GalleryFilter = .all
    /// User albums (regular + shared, not smart albums — `.smartAlbum` is a separate
    /// `PHAssetCollectionType` and never appears here), for the filter menu's Album submenu.
    /// Re-fetched on every `reload()` (an album *list* fetch, cheap relative to a video fetch)
    /// rather than once and cached, so an album created or deleted in Photos is never stuck
    /// stale for the rest of the session — there's no library change observer wired to it
    /// separately (`observeLibraryChanges()` only watches `fetchResult`).
    @Published private(set) var albums: [PHAssetCollection] = []
    /// Newest first. The loaded prefix of `fetchResult`, grown a page at a time as the user scrolls
    /// (`tileAppeared(at:)`). `PHAsset` objects are lightweight faults; the expensive part
    /// (thumbnails) is loaded lazily per visible tile and prefetched around it by `thumbnails`.
    @Published private(set) var videos: [PHAsset] = []
    /// False until the first fetch has run. Authorization resolves synchronously in `init`, so an
    /// already-authorized cold launch would otherwise render the "no videos" empty state for one
    /// frame before `reload()` has looked.
    @Published private(set) var hasLoaded = false
    @Published private(set) var resolution: Resolution?
    @Published var errorMessage: String?
    /// Active mode in the Gallery tab: Turnip (single-video clip creation) or Spinach
    /// (multi-video patching).
    @Published private(set) var galleryMode: GalleryMode = .turnip
    /// Ordered `PHAsset.localIdentifier`s selected in Spinach mode, preserving tap order for the
    /// patched sequence.
    @Published private(set) var selectedSpinachIdentifiers: [String] = []
    /// Non-nil while selected Spinach videos are resolving from Photos/iCloud.
    @Published private(set) var spinachResolution: SpinachResolutionProgress?
    /// Active resolved Spinach editing session presented over Home.
    @Published private(set) var spinachSession: SpinachSession?
    /// Navigation path of picked videos. A `SelectedVideo`'s lifetime here *is* its temp
    /// export's lifetime: `select()` resolves the tapped tile (possibly writing a composition
    /// export into tmp/), and when the element leaves the path the file must not linger —
    /// browsing back out without running an analysis is the dominant path, not an edge case.
    @Published var path: [SelectedVideo] = [] {
        didSet {
            for video in oldValue where !path.contains(video) {
                // Ordinary Photos videos point into the Photos container and this is a no-op
                // for them (`deleteTemporaryExport` discriminates on the tmp/ prefix); exports
                // are deleted the moment nothing references them anymore.
                PhotoVideoResolver.deleteTemporaryExport(for: video.asset)
                // A draft's take stays in the app's storage: it goes once the draft is finished.
                if let draftID = video.draftID, !path.contains(where: { $0.draftID == draftID }) {
                    drafts.close(draftID)
                }
            }
            for video in path where !oldValue.contains(video) {
                if let draftID = video.draftID { drafts.open(draftID) }
            }
        }
    }

    /// Whether Home is showing (or about to show) its expanded destination — `path` non-empty
    /// once a video has resolved, `resolution` non-nil from the moment a tap/browse starts
    /// resolving one, or a Spinach patch session / resolution is active. `RootTabView` reads this
    /// (not `path.isEmpty` alone) to gate the page pager and floating tab bar.
    var isPresentingDestination: Bool {
        !path.isEmpty || resolution != nil || spinachSession != nil || spinachResolution != nil
    }

    /// Whether Spinach mode currently has one or more selected videos, replacing the floating
    /// tab bar with the Spinach selection bar.
    var hasSpinachSelection: Bool {
        galleryMode == .spinach && !selectedSpinachIdentifiers.isEmpty
    }

    /// Spinach patching requires at least two selected videos to stitch together.
    var canStartSpinachPatch: Bool {
        selectedSpinachIdentifiers.count >= 2 && spinachResolution == nil
    }

    /// The most takes `partialPoses` holds.
    static let partialPoseCapacity = 8

    /// Pose frames the camera scored for takes it did not cover end to end, newest last, keyed by
    /// asset. Every resolution looks here, so a take backed out of Processing unanalyzed and
    /// opened again later — from its tile, or swiped to — still analyzes only what live inference
    /// missed. Packed to a `tmp/` scratch file for this session only, like the thumbnails: the file
    /// is deleted when its partial is discarded or evicted, and swept at launch (docs/PRIVACY.md).
    /// Bounded, because a take whose tile is never opened again is never removed.
    private var partialPoses: [(assetIdentifier: String, frames: PartialPoseFrames)] = []

    let thumbnails = ThumbnailLoader()
    /// The camera's takes not in Photos, which open on the same cover a tapped tile does.
    let drafts: DraftStore

    private let library: PHPhotoLibrary
    private let resolver: PhotoVideoResolver
    /// Deletes the videos with these `PHAsset.localIdentifier`s from Photos, which asks first.
    /// Injected so tests needn't reach Photos.
    private let deleteVideos: @Sendable (_ assetIdentifiers: [String]) async throws -> Void
    private var fetchResult: PHFetchResult<PHAsset>?
    private var changeForwarder: PhotoLibraryChangeForwarder?
    private var resolveTask: Task<Void, Never>?
    private var spinachResolveTask: Task<Void, Never>?

    /// `authorization` overrides the real `PHPhotoLibrary` read when non-nil — the screenshot
    /// harness's denied-state view needs a `GalleryFilterButton` wired to a real
    /// `VideoLibraryViewModel` (so `.disabled` is exercised by the same code path production
    /// uses, not a hand-duplicated stand-in), but reading the CI simulator's actual, un-prompted
    /// authorization status would make that harness state non-deterministic across simulator
    /// versions. Same seam shape as `library`/`resolver` above.
    init(
        library: PHPhotoLibrary = .shared(),
        resolver: PhotoVideoResolver = PhotoVideoResolver(),
        authorization: PhotoLibraryAuthorization? = nil,
        drafts: DraftStore? = nil,
        deleteVideos: @escaping @Sendable (_ assetIdentifiers: [String]) async throws -> Void = {
            try await PhotoAssetDeleter().delete(assetIdentifiers: $0)
        }
    ) {
        self.library = library
        self.resolver = resolver
        self.drafts = drafts ?? .shared
        self.deleteVideos = deleteVideos
        self.authorization =
            authorization ?? PhotoLibraryAuthorization(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    deinit {
        if let changeForwarder {
            library.unregisterChangeObserver(changeForwarder)
        }
    }

    // MARK: - Authorization + loading

    /// Prompts for access on first launch, then loads the grid. Safe to call again — a second
    /// call after a prompt just reloads.
    ///
    /// `.readWrite` rather than a read-only level because PhotoKit has none: the choices are
    /// add-only (can't enumerate) or read/write. Exporting clips back to Photos needs the write
    /// half anyway.
    func start() async {
        if authorization == .notDetermined {
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            authorization = PhotoLibraryAuthorization(status)
        }
        reload()
    }

    func reload() {
        defer { hasLoaded = true }
        guard authorization.canReadLibrary else {
            fetchResult = nil
            replaceVideos(with: [])
            return
        }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = filter.predicate
        let result: PHFetchResult<PHAsset>
        if case .album(let collection) = filter {
            result = PHAsset.fetchAssets(in: collection, options: options)
        } else {
            result = PHAsset.fetchAssets(with: options)
        }
        fetchResult = result
        replaceVideos(with: Self.prefix(of: result, count: Self.pageSize))
        observeLibraryChanges()
        loadAlbums()
    }

    /// Applies a new gallery filter and reloads the grid against it. A no-op if `filter` is
    /// already the requested value — reselecting the current row shouldn't drop the loaded
    /// prefix and thumbnail cache for nothing.
    func selectFilter(_ filter: GalleryFilter) {
        guard filter != self.filter else { return }
        self.filter = filter
        reload()
    }

    /// User albums for the filter menu's Album submenu. Not gated on `authorization.canReadLibrary`
    /// beyond `reload()`'s own guard — `PHAssetCollection.fetchAssetCollections` only ever
    /// returns what this app can already see, `.limited` included, the same way the video fetch
    /// itself is silently scoped.
    private func loadAlbums() {
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var collections: [PHAssetCollection] = []
        result.enumerateObjects { collection, _, _ in collections.append(collection) }
        // Sorted here, in Swift, rather than via a PHFetchOptions.sortDescriptors NSSortDescriptor
        // keyed on "localizedTitle" -- whether PhotoKit actually supports sorting a
        // PHAssetCollection fetch on that key is unverified, and nothing exercises this line in
        // CI (the screenshot harness never calls reload()/loadAlbums(), and the unit tests only
        // cover GalleryFilter's pure predicate) -- so a silently-ignored descriptor could ship
        // unnoticed. localizedStandardCompare is the same comparison Finder/Files use for names.
        albums = collections.sorted {
            ($0.localizedTitle ?? "").localizedStandardCompare($1.localizedTitle ?? "") == .orderedAscending
        }
    }

    /// Limited-access affordance: iOS's own picker for extending the granted subset. Presented
    /// from UIKit because SwiftUI has no wrapper for it.
    func presentLimitedLibraryPicker() {
        guard let presenter = UIApplication.shared.topViewController else { return }
        library.presentLimitedLibraryPicker(from: presenter) { [weak self] _ in
            // The change observer fires too, but the completion is the deterministic signal.
            Task { @MainActor in self?.reload() }
        }
    }

    /// Called by the grid as each tile appears: keeps the thumbnail cache centered on the visible
    /// region and grows the loaded prefix when the user nears its end.
    func tileAppeared(at index: Int) {
        thumbnails.tileAppeared(at: index, in: videos)
        if Self.shouldLoadNextPage(tileIndex: index, loadedCount: videos.count) {
            loadNextPage()
        }
    }

    /// Whether a tile appearing at `tileIndex` is close enough to the end of the loaded prefix to
    /// grow it. Split out for the same reason as `libraryChangeUpdate`: the threshold arithmetic is
    /// the part worth pinning, and the rest of `tileAppeared(at:)` needs a live thumbnail cache.
    static func shouldLoadNextPage(tileIndex: Int, loadedCount: Int) -> Bool {
        tileIndex >= loadedCount - loadMoreThreshold
    }

    /// The next slice of a fetch result to materialize, or nil when `loadedCount` already covers
    /// everything there is. Both the first page and every later one go through here, so a fetch
    /// result is never asked for zero objects and the bound lives in one place.
    static func pageRange(loadedCount: Int, total: Int, pageSize: Int) -> Range<Int>? {
        let end = min(total, loadedCount + pageSize)
        guard end > loadedCount else { return nil }
        return loadedCount..<end
    }

    private func loadNextPage() {
        guard let fetchResult,
              let range = Self.pageRange(
                  loadedCount: videos.count, total: fetchResult.count, pageSize: Self.pageSize)
        else { return }
        videos.append(contentsOf: fetchResult.objects(at: IndexSet(integersIn: range)))
    }

    /// The slice of a fetch result that materializing up to `minimumCount` needs, capped at the
    /// library's real size — nil once the loaded prefix already reaches it. Unlike `pageRange`,
    /// the target is an arbitrary count rather than a fixed page size, so this covers any gap a
    /// caller asks for in one call; `browseToNeighbor(of:offset:)`, the only caller today, only
    /// ever asks for one asset past the loaded prefix.
    static func growthRange(loadedCount: Int, total: Int, minimumCount: Int) -> Range<Int>? {
        let end = min(total, minimumCount)
        guard end > loadedCount else { return nil }
        return loadedCount..<end
    }

    /// Materializes exactly enough of the fetch result to reach `minimumCount` —
    /// `browseToNeighbor(of:offset:)`'s on-demand counterpart to the grid's own page-at-a-time
    /// `loadNextPage()`, since a browse can ask for an index the grid hasn't scrolled to yet.
    private func growPrefix(toAtLeast minimumCount: Int) {
        guard let fetchResult,
              let range = Self.growthRange(
                  loadedCount: videos.count, total: fetchResult.count, minimumCount: minimumCount)
        else { return }
        videos.append(contentsOf: fetchResult.objects(at: IndexSet(integersIn: range)))
    }

    private func observeLibraryChanges() {
        guard changeForwarder == nil else { return }
        let forwarder = PhotoLibraryChangeForwarder { [weak self] change in
            Task { @MainActor in self?.apply(change) }
        }
        library.register(forwarder)
        changeForwarder = forwarder
    }

    /// What a library change means for the grid, as plain values. `PHChange` and
    /// `PHFetchResultChangeDetails` have no public initializer, so this is the only part of
    /// `apply(_:)` that can be exercised directly.
    struct LibraryChangeUpdate: Equatable {
        /// How much of the updated fetch result to materialize.
        let prefixCount: Int
        /// Which thumbnails to re-request.
        let invalidatedIdentifiers: Set<String>
    }

    static func libraryChangeUpdate(
        loadedCount: Int,
        hasIncrementalChanges: Bool,
        changedIdentifiers: () -> [String]
    ) -> LibraryChangeUpdate {
        LibraryChangeUpdate(
            // Never shrink below what the user has already scrolled past, nor below one page.
            prefixCount: max(loadedCount, pageSize),
            // `changedObjects` is only populated for an incremental change, so it is not even
            // evaluated otherwise.
            invalidatedIdentifiers: hasIncrementalChanges ? Set(changedIdentifiers()) : []
        )
    }

    /// Re-materializes the loaded prefix against the post-change fetch result. That is O(loaded
    /// prefix), not O(library): the prefix is bounded by how far the user has scrolled, and
    /// `PHAsset` faults are cheap to create, so this stays flat regardless of library size.
    private func apply(_ change: PHChange) {
        guard let fetchResult, let details = change.changeDetails(for: fetchResult) else { return }
        let updated = details.fetchResultAfterChanges
        self.fetchResult = updated
        let update = Self.libraryChangeUpdate(
            loadedCount: videos.count,
            hasIncrementalChanges: details.hasIncrementalChanges,
            changedIdentifiers: { details.changedObjects.map(\.localIdentifier) }
        )
        videos = Self.prefix(of: updated, count: update.prefixCount)
        // Not `replaceVideos`: dropping the whole thumbnail cache on a content-only change — an
        // iCloud download finishing, a favorite toggle — would leave it empty until a tile next
        // appears, and no tile appears while the user is stationary.
        thumbnails.replaceAssets(videos, invalidating: update.invalidatedIdentifiers)
    }

    /// The grid's videos, the thumbnail cache dropped with them. Internal so tests can load a grid
    /// without a photo library.
    func replaceVideos(with assets: [PHAsset]) {
        videos = assets
        thumbnails.reset()
    }

    private static func prefix(of result: PHFetchResult<PHAsset>, count: Int) -> [PHAsset] {
        guard let range = pageRange(loadedCount: 0, total: result.count, pageSize: count) else {
            return []
        }
        return result.objects(at: IndexSet(integersIn: range))
    }

    // MARK: - Selection

    func isResolving(_ asset: PHAsset) -> Bool {
        resolution?.assetIdentifier == asset.localIdentifier
    }

    /// iCloud download progress for `asset`, or nil if it isn't the one being resolved, hasn't
    /// started downloading, or has moved past the download into the composition-export phase.
    func downloadProgress(for asset: PHAsset) -> Double? {
        isResolving(asset) ? resolution?.downloadProgress : nil
    }

    /// Resolves the tapped asset to a readable `AVURLAsset` and pushes it onto `path`. One at a
    /// time: a call while another resolution is in flight is a no-op, and `cancelSelection()`
    /// aborts it.
    /// A composition export written during resolution lives as long as its `SelectedVideo` stays
    /// on `path` — see the property's `didSet`.
    ///
    /// `detectedClips` travels with the pushed video when the caller already has them — a take
    /// the camera scored while recording — and Home then lands on the clip list instead of
    /// Processing. A tapped tile has none. `partialPose` is what the camera scored of a take it
    /// did not cover: it is kept in `partialPoses` and travels with this and every later
    /// selection of the same asset.
    func select(_ asset: PHAsset, detectedClips: DetectedClips? = nil, partialPose: PartialPoseFrames? = nil) {
        if let partialPose {
            remember(partialPose, for: asset.localIdentifier)
        }
        resolveAndInsert(asset, detectedClips: detectedClips, replacingTop: false)
    }

    private func remember(_ frames: PartialPoseFrames, for assetIdentifier: String) {
        partialPoses.removeAll { $0.assetIdentifier == assetIdentifier }
        partialPoses.append((assetIdentifier, frames))
        if partialPoses.count > Self.partialPoseCapacity {
            partialPoses.removeFirst(partialPoses.count - Self.partialPoseCapacity)
        }
    }

    /// Resolves `asset` and swaps it in for the current top of `path`, rather than pushing a new
    /// entry — Processing's swipe-to-browse between adjacent videos, so the back chevron still
    /// returns to Home in one step instead of walking back through every video swiped past.
    /// Returns whether a resolution started; `false` means one was already in flight.
    @discardableResult
    func browse(to asset: PHAsset) -> Bool {
        resolveAndInsert(asset, detectedClips: nil, replacingTop: true)
    }

    /// The loaded asset with this identifier, or nil once it has left the library (or never
    /// entered the grid — a take the camera just saved reaches `path` before the library change
    /// that lists it lands).
    func asset(withIdentifier identifier: String) -> PHAsset? {
        videos.first { $0.localIdentifier == identifier }
    }

    /// The neighbor at `offset` from `assetIdentifier` — `-1` for the one before it in the grid
    /// (`videos` is newest-first, so that's the chronologically newer video), `+1` for the one
    /// after (older) — or nil at that end of the grid. Read straight from the fetch result when
    /// it sits past the loaded prefix, so this reaches the whole library without growing
    /// `videos`: a pure read, safe to call from a view body. `browseToNeighbor(of:offset:)` is
    /// the mutating counterpart for when the swipe actually lands.
    func neighbor(of assetIdentifier: String, offset: Int) -> PHAsset? {
        guard let currentIndex = videos.firstIndex(where: { $0.localIdentifier == assetIdentifier })
        else { return nil }
        let total = fetchResult?.count ?? videos.count
        guard let index = Self.neighborIndex(currentIndex: currentIndex, offset: offset, count: total)
        else { return nil }
        return index < videos.count ? videos[index] : fetchResult?.object(at: index)
    }

    /// Resolves the neighbor at `offset` from `assetIdentifier` and browses to it, growing the
    /// loaded prefix first if it sits past what's currently materialized. Call only in response
    /// to user action (the swipe gesture), never from a view body: growing the prefix publishes
    /// into `videos`, which SwiftUI disallows from within a view update. Returns whether a
    /// resolution started, so the swipe that asked can tell a landing in progress from a no-op.
    @discardableResult
    func browseToNeighbor(of assetIdentifier: String, offset: Int) -> Bool {
        guard let currentIndex = videos.firstIndex(where: { $0.localIdentifier == assetIdentifier })
        else { return false }
        let candidate = currentIndex + offset
        if candidate >= videos.count {
            growPrefix(toAtLeast: candidate + 1)
        }
        guard let index = Self.neighborIndex(currentIndex: currentIndex, offset: offset, count: videos.count)
        else { return false }
        return browse(to: videos[index])
    }

    /// The index arithmetic behind `neighbor(of:offset:)` and `browseToNeighbor(of:offset:)`,
    /// split out as the reachable, testable seam — `videos` itself only comes from a live
    /// `PHFetchResult`.
    static func neighborIndex(currentIndex: Int, offset: Int, count: Int) -> Int? {
        let candidate = currentIndex + offset
        guard candidate >= 0, candidate < count else { return nil }
        return candidate
    }

    func cancelSelection() {
        resolveTask?.cancel()
    }

    // MARK: - Drafts

    /// Opens a take the camera just made a draft of, as `select(_:detectedClips:partialPose:)` opens
    /// a tapped tile's video: on the clip list when live inference covered it, on Processing with
    /// what it did score otherwise. Nothing to resolve: the take is a file of the app's own.
    func open(_ draft: Draft, detectedClips: DetectedClips?, partialPose: PartialPoseFrames?) {
        guard resolution == nil,
              let video = selection(of: draft, detectedClips: detectedClips, partialPose: partialPose)
        else { return }
        errorMessage = nil
        path.append(video)
    }

    /// Reopens a draft from Home's Drafts row where it was left: on the clip list with its clips and
    /// the analysis they were cut from, or on Processing when it was never analyzed, where an
    /// analysis reuses what is kept in the draft's own pose archive and "Clip it" picks its clips
    /// back up. Holds the cover's resolving state while the analysis is read, as a tapped tile does
    /// while it resolves.
    func reopen(_ tapped: Draft) {
        // The store's own, which may be a moment ahead of the row's.
        let draft = drafts.draft(tapped.id) ?? tapped
        guard resolution == nil else { return }
        errorMessage = nil
        resolution = Resolution(assetIdentifier: draft.assetIdentifier, downloadProgress: nil)
        resolveTask = Task {
            defer { resolution = nil }
            var analysis: DraftAnalysis?
            if draft.clips != nil {
                analysis = await drafts.analysis(for: draft.id)
            }
            guard !Task.isCancelled,
                  var video = selection(of: draft, detectedClips: analysis?.detection, partialPose: nil)
            else { return }
            if analysis != nil {
                video.draftClips = draft.clips
            }
            path.append(video)
        }
    }

    private func selection(
        of draft: Draft, detectedClips: DetectedClips?, partialPose: PartialPoseFrames?
    ) -> SelectedVideo? {
        guard let url = drafts.videoURL(for: draft.id) else { return nil }
        return SelectedVideo(
            assetIdentifier: draft.assetIdentifier, asset: AVURLAsset(url: url), duration: draft.duration,
            detectedClips: detectedClips, partialPose: detectedClips == nil ? partialPose : nil, draftID: draft.id)
    }

    /// Processing's trash (`VideoTrash`): deletes `video` from Photos, which asks first, and names
    /// the video that takes its place, the next in the grid or the previous at its end. Both are
    /// read before the delete: the library change that follows it takes the deleted video out of
    /// the grid they are measured in. A decline keeps the video, and the screen on it.
    func trash(_ video: SelectedVideo) async -> VideoTrashOutcome {
        if let draftID = video.draftID {
            // Not in Photos and not in the grid: the screen asked first, and leaves.
            drafts.finish(draftID)
            return .close
        }
        let identifier = video.assetIdentifier
        let following = neighbor(of: identifier, offset: 1)
        let preceding = following == nil ? neighbor(of: identifier, offset: -1) : nil
        do {
            try await deleteVideos([identifier])
        } catch let error as PHPhotosError where error.code == .userCancelled {
            return .kept
        } catch {
            return .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        if let following {
            return .slide(.next) { [weak self] in self?.browse(to: following) ?? false }
        }
        if let preceding {
            return .slide(.previous) { [weak self] in self?.browse(to: preceding) ?? false }
        }
        return .close
    }

    /// Returns `false` without doing anything while another resolution is in flight.
    @discardableResult
    private func resolveAndInsert(
        _ asset: PHAsset, detectedClips: DetectedClips?, replacingTop: Bool
    ) -> Bool {
        guard resolution == nil else { return false }
        errorMessage = nil
        resolution = Resolution(assetIdentifier: asset.localIdentifier, downloadProgress: nil)

        resolveTask = Task {
            defer { resolution = nil }
            do {
                let identifier = asset.localIdentifier
                let avAsset = try await resolver.resolve(asset) { progress in
                    Task { @MainActor in
                        // A cancelled request can still emit a tick or two; don't let a stale one
                        // paint a download ring on whatever the user tapped next.
                        if self.resolution?.assetIdentifier == identifier {
                            // The phase is monotonic by construction: once `.exporting` has
                            // landed, a late `.downloading` tick must not flip the banner back
                            // to a determinate download bar for the rest of the export.
                            self.resolution?.apply(progress)
                        }
                    }
                }
                guard !Task.isCancelled else {
                    // The export finished but the task was cancelled before it lands: no
                    // `SelectedVideo` ever enters `path`, so the `didSet` cleanup never sees
                    // the file. Delete it here — ordinary Photos videos are a no-op.
                    PhotoVideoResolver.deleteTemporaryExport(for: avAsset)
                    return
                }
                if replacingTop, path.isEmpty {
                    // The screen this browse meant to replace is gone — the user backed out
                    // to Home while a neighbor was still resolving. Landing on `path.append`
                    // here would push that screen right back, so drop the result instead, the
                    // same as an ordinary cancellation.
                    PhotoVideoResolver.deleteTemporaryExport(for: avAsset)
                    return
                }
                let video = SelectedVideo(
                    assetIdentifier: identifier, asset: avAsset, duration: asset.duration,
                    detectedClips: detectedClips,
                    partialPose: detectedClips == nil
                        ? partialPoses.last { $0.assetIdentifier == identifier }?.frames : nil)
                if replacingTop {
                    path[path.count - 1] = video
                } else {
                    path.append(video)
                }
            } catch is CancellationError {
                // User backed out; nothing to report.
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
        return true
    }

    // MARK: - Spinach

    /// Switches between Turnip (single-video clip creation) and Spinach (multi-video patching).
    func toggleGalleryMode() {
        setGalleryMode(galleryMode.toggled)
    }

    /// Sets the active gallery mode, cancelling any in-flight resolution and clearing selection
    /// when leaving Spinach mode.
    func setGalleryMode(_ mode: GalleryMode) {
        guard mode != galleryMode else { return }
        if mode == .spinach {
            cancelSelection()
        } else {
            cancelSpinachResolution()
            selectedSpinachIdentifiers = []
        }
        galleryMode = mode
    }

    /// Toggles selection of a video identifier in Spinach mode, preserving tap order for the
    /// patched sequence.
    func toggleSpinachSelection(_ identifier: String) {
        guard galleryMode == .spinach, spinachResolution == nil else { return }
        if let index = selectedSpinachIdentifiers.firstIndex(of: identifier) {
            selectedSpinachIdentifiers.remove(at: index)
        } else {
            selectedSpinachIdentifiers.append(identifier)
        }
    }

    /// 1-based sequence badge number for `identifier`, or `nil` when not selected.
    func spinachSelectionOrder(for identifier: String) -> Int? {
        selectedSpinachIdentifiers.firstIndex(of: identifier).map { $0 + 1 }
    }

    /// Clears all selected videos in Spinach mode.
    func clearSpinachSelection() {
        cancelSpinachResolution()
        selectedSpinachIdentifiers = []
    }

    /// Cancels an in-flight multi-video Spinach resolution.
    func cancelSpinachResolution() {
        spinachResolveTask?.cancel()
        spinachResolveTask = nil
        spinachResolution = nil
    }

    /// Resolves all selected videos in order via `PhotoVideoResolver` and opens `SpinachSession`.
    func startSpinachPatch() {
        guard canStartSpinachPatch else { return }
        let orderedAssets = resolveSelectedAssets(for: selectedSpinachIdentifiers)
        guard orderedAssets.count >= 2 else {
            errorMessage = String(localized: "Select at least two available videos to patch together.")
            return
        }
        errorMessage = nil
        spinachResolution = SpinachResolutionProgress(
            currentIndex: 0, totalCount: orderedAssets.count, phase: nil
        )
        spinachResolveTask = Task {
            await resolveSpinachBatch(orderedAssets)
        }
    }

    /// Resolves an arbitrary ordered list of gallery video identifiers into `SpinachSourceClip`s,
    /// reporting per-clip progress via `onProgress`. Used when appending more clips inside an
    /// already-open Spinach editor session.
    func resolveSpinachClips(
        identifiers: [String],
        onProgress: @escaping @MainActor (SpinachResolutionProgress) -> Void
    ) async throws -> [SpinachSourceClip] {
        let orderedAssets = resolveSelectedAssets(for: identifiers)
        guard !orderedAssets.isEmpty else { return [] }
        return try await resolveSpinachAssets(orderedAssets, onProgress: onProgress)
    }

    private func resolveSpinachBatch(_ orderedAssets: [PHAsset]) async {
        defer {
            spinachResolution = nil
            spinachResolveTask = nil
        }
        do {
            let resolved = try await resolveSpinachAssets(orderedAssets) { [weak self] progress in
                self?.spinachResolution = progress
            }
            try Task.checkCancellation()
            spinachSession = SpinachSession(sources: resolved)
        } catch is CancellationError {
            // Cancelled by user; partial temporary exports already cleaned up.
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func resolveSpinachAssets(
        _ orderedAssets: [PHAsset],
        onProgress: @escaping @MainActor (SpinachResolutionProgress) -> Void
    ) async throws -> [SpinachSourceClip] {
        var resolved: [SpinachSourceClip] = []
        do {
            for (index, asset) in orderedAssets.enumerated() {
                try Task.checkCancellation()
                let source = try await resolveOneSpinachAsset(
                    asset, index: index, total: orderedAssets.count, onProgress: onProgress
                )
                resolved.append(source)
            }
            try Task.checkCancellation()
            return resolved
        } catch {
            Self.deleteTemporaryExports(in: resolved)
            throw error
        }
    }

    @MainActor
    private final class SpinachPhaseTracker {
        var progress: SpinachResolutionProgress
        private var isFinished = false

        init(index: Int, total: Int) {
            progress = SpinachResolutionProgress(currentIndex: index, totalCount: total, phase: nil)
        }

        func apply(_ phase: ResolutionProgress) -> SpinachResolutionProgress? {
            guard !isFinished else { return nil }
            if case .exporting = progress.phase, case .downloading = phase { return nil }
            progress.phase = phase
            return progress
        }

        func finish() {
            isFinished = true
        }
    }

    private func resolveOneSpinachAsset(
        _ asset: PHAsset,
        index: Int,
        total: Int,
        onProgress: @escaping @MainActor (SpinachResolutionProgress) -> Void
    ) async throws -> SpinachSourceClip {
        let tracker = SpinachPhaseTracker(index: index, total: total)
        defer { tracker.finish() }
        onProgress(tracker.progress)
        let avAsset = try await resolver.resolve(asset) { progress in
            Task { @MainActor in
                if let updated = tracker.apply(progress) {
                    onProgress(updated)
                }
            }
        }
        if Task.isCancelled {
            PhotoVideoResolver.deleteTemporaryExport(for: avAsset)
            throw CancellationError()
        }
        return await Self.makeSpinachSourceClip(
            assetIdentifier: asset.localIdentifier,
            avAsset: avAsset,
            fallbackDuration: asset.duration,
            fallbackPixelSize: CGSize(width: asset.pixelWidth, height: asset.pixelHeight)
        )
    }

    private static func deleteTemporaryExports(in sources: [SpinachSourceClip]) {
        for source in sources {
            PhotoVideoResolver.deleteTemporaryExport(for: source.asset)
        }
    }

    /// Closes the active Spinach session and cleans up any temporary composition exports created
    /// while resolving its source videos.
    func dismissSpinachSession(clearSelection: Bool = false) {
        if let session = spinachSession {
            for source in session.sources {
                PhotoVideoResolver.deleteTemporaryExport(for: source.asset)
            }
        }
        spinachSession = nil
        if clearSelection {
            selectedSpinachIdentifiers = []
        }
    }

    private func resolveSelectedAssets(for identifiers: [String]) -> [PHAsset] {
        var byIdentifier: [String: PHAsset] = Dictionary(
            uniqueKeysWithValues: videos.map { ($0.localIdentifier, $0) }
        )
        let missing = identifiers.filter { byIdentifier[$0] == nil }
        if !missing.isEmpty {
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: missing, options: nil)
            fetched.enumerateObjects { asset, _, _ in
                byIdentifier[asset.localIdentifier] = asset
            }
        }
        return identifiers.compactMap { byIdentifier[$0] }
    }

    private static func makeSpinachSourceClip(
        assetIdentifier: String,
        avAsset: AVURLAsset,
        fallbackDuration: TimeInterval,
        fallbackPixelSize: CGSize
    ) async -> SpinachSourceClip {
        let loadedDuration = (try? await avAsset.load(.duration).seconds) ?? fallbackDuration
        let duration = loadedDuration.isFinite && loadedDuration > 0 ? loadedDuration : fallbackDuration
        var displaySize = fallbackPixelSize
        if let videoTrack = try? await avAsset.loadTracks(withMediaType: .video).first,
           let naturalSize = try? await videoTrack.load(.naturalSize),
           let preferredTransform = try? await videoTrack.load(.preferredTransform) {
            let computed = VideoTrackGeometry(
                naturalSize: naturalSize, preferredTransform: preferredTransform
            ).displayedSize
            if computed.width > 0, computed.height > 0 {
                displaySize = computed
            }
        }
        let audioTracks = (try? await avAsset.loadTracks(withMediaType: .audio)) ?? []
        return SpinachSourceClip(
            assetIdentifier: assetIdentifier,
            asset: avAsset,
            sourceDuration: duration,
            displaySize: displaySize,
            hasAudio: !audioTracks.isEmpty
        )
    }
}

private extension UIApplication {
    /// The view controller to present the limited-library picker from: the foreground scene's
    /// key window root, following any presentation chain to the top.
    var topViewController: UIViewController? {
        let scene = connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        var controller = scene?.keyWindow?.rootViewController
        while let presented = controller?.presentedViewController {
            controller = presented
        }
        return controller
    }
}
