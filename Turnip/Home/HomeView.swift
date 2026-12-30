import AVFoundation
import Photos
import SwiftUI

/// Home / Video Gallery per docs/UIUX.md: the gallery page *is* the video picker — a grid of every
/// video in the Photos library, newest first, three columns across an iPhone and up to six across a
/// wider screen, after a first tile that opens the camera. Tapping a video tile is the "pick"
/// action. The view model is owned by `RootTabView` (shared with the camera, whose finished
/// recordings feed into the same `select(_:)` a tapped tile calls) rather than by this view, and so
/// are the camera and the Settings sheet, which iPhone Duo's vertical bar opens from outside Home.
struct HomeView: View {
    @ObservedObject var viewModel: VideoLibraryViewModel
    /// Slides the camera up over the gallery (`RootTabView`), from the grid's first tile.
    let openCamera: () -> Void
    /// Opens the Settings sheet (`RootTabView`), from the gear in Home's bar.
    let openSettings: () -> Void
    /// Plain reference, not `@ObservedObject`: this view never displays a setting's value,
    /// it only reads `analysisGranularity` at navigation time. `@ObservedObject` here would
    /// re-run this view's whole body — including the video grid's `ForEach` — on every
    /// keystroke in the Settings sheet's album-name field, for a value this view never shows.
    private let settings = TurnipSettingsStore.shared
    /// Stable for the life of one tap-to-close cycle — its own `id` never changes even though
    /// the video showing inside it can (`VideoLibraryViewModel.browse(to:)` replacing `path`'s top
    /// element while this cover is up). See docs/EXPANSION_TRANSITIONS.md, "Stable presentation
    /// identity", for why a cover bound directly to a changing video would re-slide on every browse.
    @State private var presentationSlot: HomePresentationSlot?
    /// Whether the expanded video's tile is hidden under the cover's flying card. Not simply
    /// "is a slot presented": the cover takes a few frames to actually appear after
    /// `presentSlot`, and a tile hidden before its stand-in exists leaves an empty slot in the
    /// grid meanwhile. Set by the container the instant its flight starts, cleared when it
    /// slides off sideways (the grid shows through as it goes) and on every new presentation.
    @State private var hidesSourceTile = false
    /// Every visible tile's own frame, keyed by asset identifier — bubbled up from
    /// `VideoGalleryView`'s tiles via `VideoTileFramePreferenceKey` rather than threaded down,
    /// since a preference already climbs the view tree with no plumbing needed.
    @State private var tileFrames: [String: CGRect] = [:]
    @State private var tileThumbnails: [String: UIImage] = [:]
    @State private var showsSpinachSavedNotice = false

    var body: some View {
        NavigationStack {
            content
                // Root-only — pushed screens declare their own bars. `HomeNavigationBar` places
                // the leading Turnip/Spinach mode toggle and the trailing filter and settings
                // controls — see its doc comment for why that placement differs between iOS 26
                // and earlier.
                .modifier(HomeNavigationBar(
                    viewModel: viewModel,
                    showSettings: openSettings,
                    showsModeToggle: viewModel.authorization != .notDetermined))
        }
        .overlay(alignment: .top) { spinachSavedNoticeOverlay }
        .onPreferenceChange(VideoTileFramePreferenceKey.self) { tileFrames = $0 }
        .task { await viewModel.start() }
        .errorAlert("Couldn't open video", message: $viewModel.errorMessage)
        .fullScreenCover(item: $presentationSlot) { slot in
            expansion(for: slot)
        }
        .fullScreenCover(
            item: Binding(
                get: { viewModel.spinachSession },
                set: { if $0 == nil { viewModel.dismissSpinachSession() } }
            )
        ) { session in
            spinachCover(for: session)
        }
        // `select(_:)`/`browse(to:)` both land here, including the camera's own finished
        // recordings — which never went through a tile tap here, so nothing has created a
        // slot yet. Creates one lazily in that case, with no tile frame to fly from (the
        // container's own fallback centers a small square instead).
        .onChange(of: viewModel.path.isEmpty) { isEmpty in
            if isEmpty {
                presentationSlot = nil
            } else if presentationSlot == nil, let video = viewModel.path.last {
                // `detectedClips` already non-nil here means this lands straight on
                // `ClipListView` (the full-screen fallback is already correct for that), so no
                // aspect-ratio guess — only a video headed for `ProcessingView` needs one.
                let aspectRatio = video.detectedClips == nil
                    ? viewModel.asset(withIdentifier: video.assetIdentifier).flatMap(Self.pixelAspectRatio)
                    : nil
                presentSlot(HomePresentationSlot(
                    tappedAssetIdentifier: video.assetIdentifier, initialAspectRatio: aspectRatio))
            }
        }
        // The cover's own `dismiss()` (its reverse flight's final step) only clears
        // `presentationSlot`, the thing it's actually bound to — this is what cleans up the
        // rest of the selection state behind it once that happens.
        .onChange(of: presentationSlot?.id) { id in
            guard id == nil else { return }
            viewModel.path = []
            viewModel.cancelSelection()
        }
    }

    private func spinachCover(for session: SpinachSession) -> some View {
        SpinachView(
            session: session,
            libraryViewModel: viewModel,
            initialThumbnails: tileThumbnails,
            onDismiss: { saved in
                viewModel.dismissSpinachSession(clearSelection: saved)
                if saved {
                    showsSpinachSavedNotice = true
                }
            }
        )
    }

    @ViewBuilder
    private var spinachSavedNoticeOverlay: some View {
        if showsSpinachSavedNotice {
            GlassNoticeView(
                message: "Saved to Photos",
                isPresented: $showsSpinachSavedNotice
            )
            .padding(.top, ScreenHeaderMetrics.barHeight + 8)
            .accessibilityIdentifier("spinach-saved-notice")
        }
    }

    /// Sets `presentationSlot`, suppressing the system's own slide-up transition for the
    /// cover's appearance: `HomeExpansionContainer` plays its own flight from `progress = 0`,
    /// which renders identically to the tile still sitting there (now hidden, replaced by the
    /// container's own card at the same frame) — any extra system animation on top shows as
    /// the whole screen additionally sliding up from the bottom during the transition. See
    /// `SystemTransition` for why suppressing it takes both SwiftUI and UIKit.
    private func presentSlot(_ slot: HomePresentationSlot) {
        hidesSourceTile = false
        SystemTransition.present { presentationSlot = slot }
    }

    /// The video Processing's swipe reaches at `offset` (`-1` previous, `+1` next) — nil when
    /// `viewModel.neighbor` says there's nothing there, which is what makes the swipe give
    /// only a little at that end of the grid instead of wrapping around. `neighbor` is a pure
    /// read, safe to call here in the view body; the actual browse — which can grow
    /// `viewModel.videos`, a published mutation — happens only once the swipe lands.
    private func browseNeighbor(of video: SelectedVideo, offset: Int) -> BrowseNeighbor? {
        guard let asset = viewModel.neighbor(of: video.assetIdentifier, offset: offset) else { return nil }
        return BrowseNeighbor(
            poster: posterLoader(for: asset),
            browse: { viewModel.browseToNeighbor(of: video.assetIdentifier, offset: offset) })
    }

    private func posterLoader(for asset: PHAsset) -> PosterLoader {
        { pixelSize in await viewModel.thumbnails.poster(for: asset, pixelSize: pixelSize) }
    }

    /// A draft's poster: its take's first frame, the frame Processing opens on.
    private func takePosterLoader(for asset: AVAsset) -> PosterLoader {
        { pixelSize in await TakePoster.image(of: asset, maxPixelSize: pixelSize).map(UIImage.init(cgImage:)) }
    }

    /// Where a video lands once it has clips to name: Clip List, over the detection's clips, from
    /// which a tile opens Name Clips. `analysisSkipped` is Processing's "Clip it" path: the
    /// detection is empty because nothing looked, not because nothing was found, so the list
    /// doesn't say "No tricks found". The camera path never skips; it always has a real
    /// detection, and no Processing screen under it to `analyze` on.
    ///
    /// A draft's list starts from the clips it was left with when it has them: those a reopened
    /// draft carries (`SelectedVideo.draftClips`), or, past a "Clip it", whatever an earlier visit
    /// kept. It keeps a fresh analysis in the draft, for a reopen to cut its clips from again.
    private func labeling(
        for video: SelectedVideo,
        detection: DetectedClips,
        asset: AVURLAsset,
        analysisSkipped: Bool = false,
        popToRoot: @escaping () -> Void,
        analyze: (() -> Void)? = nil
    ) -> ClipListView {
        let draft = video.draftID.flatMap(viewModel.drafts.draft)
        let keptClips = video.draftClips ?? (analysisSkipped ? draft?.clips : nil)
        return ClipListView(
            items: keptClips ?? detection.clips.map {
                ClipListItem(
                    window: $0.window, cropRect: $0.cropRect, personID: $0.personID,
                    names: $0.proposal?.prefilledNames ?? [], isAutoDetected: true, proposal: $0.proposal,
                    proposedFrames: $0.proposedFrames, confidence: $0.confidence)
            },
            poseFrames: detection.poseFrames,
            people: detection.people,
            windowEmbeddings: detection.windowEmbeddings,
            asset: asset,
            assetIdentifier: video.assetIdentifier,
            duration: video.duration,
            draft: draft.map {
                ClipListDraft(
                    store: viewModel.drafts, draft: $0,
                    analysis: video.draftClips == nil && !analysisSkipped ? DraftAnalysis(detection) : nil)
            },
            showsNoTricksFound: video.draftClips == nil && detection.clips.isEmpty && !analysisSkipped,
            popToRoot: popToRoot,
            analyze: analyze
        )
    }

    /// The identifier the cover is currently showing: the resolved video once `path` has one,
    /// else whichever tile the slot was opened for (or, for a camera-originated slot with no
    /// tile tap behind it, nil — the container's fallback then stands in for both the source
    /// frame and the thumbnail).
    private func currentIdentifier(for slot: HomePresentationSlot) -> String? {
        viewModel.path.last?.assetIdentifier ?? slot.tappedAssetIdentifier
    }

    /// The cover's whole content: `HomeExpansionContainer`'s flying card/scrim, wrapping
    /// whichever of three states applies — still resolving, resolved onto Processing, or
    /// resolved straight onto the clip list (a video the camera already analyzed). All three
    /// read `viewModel` live, not a value captured at open time, so a browse mid-presentation
    /// (changing `path`'s top) updates the content in place rather than needing a new slot.
    private func expansion(for slot: HomePresentationSlot) -> some View {
        let identifier = currentIdentifier(for: slot)
        let container = HomeExpansionContainer(
            sourceFrame: { identifier.flatMap { tileFrames[$0] } },
            thumbnail: identifier.flatMap { tileThumbnails[$0] },
            poster: identifier.flatMap { viewModel.thumbnails.cachedPoster(for: $0) },
            initialAspectRatio: slot.initialAspectRatio,
            content: { handlers in destinationContent(identifier: identifier, handlers: handlers) },
            onFlightStarted: { hidesSourceTile = true },
            onSlideOutStarted: { hidesSourceTile = false }
        )
        // Lets the grid show through the cover while the card/scrim animate —
        // `HomeExpansionContainer` draws its own opaque scrim at `progress`, so without
        // this the system's default opaque cover background would hide the grid the whole
        // flight is supposed to reveal. iOS 16.4+ only; earlier OSes keep the flight
        // animation but lose the reveal-through-flight.
        return Group {
            if #available(iOS 16.4, *) {
                container.presentationBackground(.clear)
            } else {
                container
            }
        }
    }

    /// One `NavigationStack` for the whole cover, mounted immediately when it appears rather
    /// than created fresh partway through (inside the `if let video = viewModel.path.last`
    /// branch) once the tapped video's async resolve lands. A `NavigationStack` is a real
    /// `UINavigationController`; creating one *mid-presentation* gave it a first UIKit layout
    /// pass (nav bar hidden, safe area settling) that animated into place instead of snapping —
    /// read from the outside as the whole page sliding up from the bottom, on top of (and
    /// independent from) this container's own card/scrim flight. Mounting it at `progress ≈ 0`
    /// — while `content(closeHandlers)` is still near-invisible behind the card — makes that
    /// first layout pass happen off-screen, and the resolve landing becomes an ordinary root-
    /// content swap inside an already-settled controller instead of the controller's own birth.
    @ViewBuilder
    private func destinationContent(
        identifier: String?, handlers: HomeExpansionCloseHandlers
    ) -> some View {
        NavigationStack {
            Group {
                if let video = viewModel.path.last {
                    if let detection = video.detectedClips {
                        labeling(
                            for: video, detection: detection, asset: video.asset,
                            popToRoot: handlers.onRequestSlideClose)
                            // The list has no backdrop of its own and the stack's is made
                            // see-through below, so it gets one here — hidden, like a video
                            // surface, until the flying card has landed.
                            .background(Color(.systemBackground).ignoresSafeArea().expansionVideoSurface())
                    } else {
                        processing(for: video, handlers: handlers)
                    }
                } else {
                    ResolvingDestination(
                        thumbnail: identifier.flatMap { tileThumbnails[$0] },
                        resolution: viewModel.resolution,
                        cancel: {
                            viewModel.cancelSelection()
                            handlers.onRequestClose()
                        })
                    // Matches `ProcessingView`'s own bar state (`.toolbar(.hidden, for:
                    // .navigationBar)`), so the swap from this to it never flips the bar
                    // shown→hidden on top of the root-content swap.
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationBarBackButtonHidden(true)
                }
            }
            // See-through, so `HomeExpansionContainer` can fade this content in over its
            // flying card; the container's scrim is the backdrop until each destination's
            // own (cut in with its video surface) takes over.
            .expansionTransparentNavigationContainer()
        }
    }

    /// Processing, for a video with no clips yet: a tapped tile's, or a draft never analyzed.
    private func processing(for video: SelectedVideo, handlers: HomeExpansionCloseHandlers) -> some View {
        ProcessingView(
            video: video,
            runner: ProcessingPipeline(
                sampleRate: settings.analysisGranularity,
                poseArchive: video.draftID.map(viewModel.drafts.poseArchive) ?? .shared),
            autostart: false,
            // The clip list it pushes pops sideways back to Home; this
            // screen's own chevron still flies back into the tile.
            popToRoot: handlers.onRequestSlideClose,
            // A draft's is its Drafts tile's own, the take's first frame too.
            initialPoster: video.draftID == nil
                ? viewModel.thumbnails.cachedPoster(for: video.assetIdentifier)
                : tileThumbnails[video.assetIdentifier],
            poster: video.draftID == nil
                ? viewModel.asset(withIdentifier: video.assetIdentifier).map(posterLoader)
                : takePosterLoader(for: video.asset),
            previous: browseNeighbor(of: video, offset: -1),
            next: browseNeighbor(of: video, offset: 1),
            // Renders this screen's browse-in-flight overlay from the same
            // `Resolution` state `ResolutionBanner` already shows on the grid.
            // Almost always the swipe this screen just triggered; showing it
            // for the rare unrelated case too (a camera recording resolving in
            // the background) is harmless — it just dims an already-paused video.
            browsingNeighbor: viewModel.resolution,
            cancelBrowsing: viewModel.cancelSelection,
            // A video in Photos is asked about by iOS itself; a draft by this screen.
            trash: VideoTrash(asksFirst: video.draftID != nil) { await viewModel.trash(video) },
            onRequestClose: handlers.onRequestClose,
            dismissGestureHooks: .init(
                onChanged: handlers.dismissTranslationChanged,
                onEnded: handlers.dismissEnded,
                onCancelled: handlers.dismissCancelled),
            destination: { result, actions in
                labeling(
                    for: video, detection: result.detection, asset: result.asset,
                    analysisSkipped: result.analysisSkipped,
                    popToRoot: actions.popToRoot, analyze: actions.analyze)
            }
        )
        // Ties the screen's identity to the video it's showing: without this,
        // browsing to a neighbor replaces `path`'s top element but SwiftUI can
        // reuse the existing `ProcessingView`, leaving its `@StateObject` and
        // player pointed at the video that just left.
        .id(video.assetIdentifier)
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.authorization {
        case .notDetermined:
            // The system permission prompt is up; nothing useful to draw behind it.
            ProgressView()
        case .denied(let restricted):
            VStack(spacing: 0) {
                Color.clear.frame(height: ScreenHeaderMetrics.itemRowHeight)
                PhotosAccessDeniedView(restricted: restricted)
            }
        case .authorized, .limited:
            VideoGalleryView(
                viewModel: viewModel,
                hiddenAssetIdentifier: hidesSourceTile ? presentationSlot.flatMap(currentIdentifier) : nil,
                isCovered: presentationSlot != nil || viewModel.spinachSession != nil,
                onCameraTapped: openCamera,
                onTileTapped: { asset, thumbnail in
                    if viewModel.galleryMode == .spinach {
                        if let thumbnail {
                            tileThumbnails[asset.localIdentifier] = thumbnail
                        }
                        viewModel.toggleSpinachSelection(asset.localIdentifier)
                        return
                    }
                    // A second tap before the cover is up (it takes a few frames to appear)
                    // must not replace the slot that's already presenting.
                    guard presentationSlot == nil else { return }
                    // A grid tap always calls `select(asset)` below with no `detectedClips`, so
                    // this always lands on `ProcessingView` once resolved — always worth an
                    // aspect-ratio guess, known synchronously from the tapped `PHAsset` itself
                    // (see `HomeExpansionContainer.initialAspectRatio`'s own doc comment for why
                    // this can't just wait for the real measurement instead).
                    presentSlot(HomePresentationSlot(
                        tappedAssetIdentifier: asset.localIdentifier,
                        initialAspectRatio: Self.pixelAspectRatio(of: asset)))
                    if let thumbnail {
                        tileThumbnails[asset.localIdentifier] = thumbnail
                    }
                    viewModel.select(asset)
                },
                onDraftTapped: { draft, thumbnail in
                    guard presentationSlot == nil else { return }
                    // Only a draft never analyzed lands on Processing, the one that needs a guess;
                    // the poster is the take's own frame, upright, so it has the video's shape.
                    presentSlot(HomePresentationSlot(
                        tappedAssetIdentifier: draft.assetIdentifier,
                        initialAspectRatio: draft.clips == nil ? thumbnail?.size : nil))
                    if let thumbnail {
                        tileThumbnails[draft.assetIdentifier] = thumbnail
                    }
                    viewModel.reopen(draft)
                },
                onThumbnailLoaded: { identifier, image in
                    tileThumbnails[identifier] = image
                })
        }
    }

    /// `PHAsset.pixelWidth`/`pixelHeight` already reflect display orientation — the same thing
    /// `VideoTrackGeometry.displayedSize` computes from a track's `naturalSize` +
    /// `preferredTransform`, just available synchronously, with no asset resolve needed. `nil`
    /// for the degenerate dimensions PhotoKit can report while an asset's metadata is still
    /// settling.
    private static func pixelAspectRatio(of asset: PHAsset) -> CGSize? {
        guard asset.pixelWidth > 0, asset.pixelHeight > 0 else { return nil }
        return CGSize(width: asset.pixelWidth, height: asset.pixelHeight)
    }
}

/// `HomeView`'s stable fullScreenCover identity — see its own `presentationSlot` doc comment.
private final class HomePresentationSlot: Identifiable {
    let id = UUID()
    let tappedAssetIdentifier: String
    /// See `HomeExpansionContainer.initialAspectRatio`'s own doc comment — `nil` when this
    /// slot's video is already known to land straight on `ClipListView`, which never
    /// letterboxes.
    let initialAspectRatio: CGSize?
    init(tappedAssetIdentifier: String, initialAspectRatio: CGSize?) {
        self.tappedAssetIdentifier = tappedAssetIdentifier
        self.initialAspectRatio = initialAspectRatio
    }
}

/// The destination while a tapped tile's video is still resolving (PhotoKit fetch, possibly an
/// iCloud download) — Photos-faithful: the flight happens instantly on tap, onto this full-
/// screen poster-plus-progress state, rather than waiting for the resolve to finish before
/// showing any motion. Shares `ResolutionProgressContent` with `ProcessingView.browsingOverlay`,
/// since this is the same situation (a swipe or tap landed on a video that needs a moment) for
/// the first video instead of a neighbor.
private struct ResolvingDestination: View {
    let thumbnail: UIImage?
    let resolution: VideoLibraryViewModel.Resolution?
    let cancel: () -> Void

    /// Whether the progress box is up. Lags this view's appearance by `progressDelay`, the
    /// way `ProcessingView.browsingOverlayDelay` lags a browse: a local video resolves during
    /// the opening flight, and a box that fades in with the flight's chrome only to be
    /// replaced by `ProcessingView`'s controls a few frames later would read as a flicker.
    @State private var showsProgress = false

    private static let progressDelay: TimeInterval = 0.4

    var body: some View {
        ZStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea()
                }
            }
            // The flying card draws the same poster until it lands.
            .expansionVideoSurface()
            if showsProgress {
                progressBox
                    .transition(.opacity)
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(Self.progressDelay))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.15)) { showsProgress = true }
        }
    }

    private var progressBox: some View {
        ResolutionProgressContent(resolution: resolution, cancel: cancel)
            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
    }
}

/// The settings entry point's pre-iOS 26 fallback: `HomeNavigationBar` and `ProfileNavigationBar`
/// hide the real navigation bar outright on those OSes (no Liquid Glass to anchor a toolbar item
/// to), so this instead floats in a manually-styled corner overlay, which supplies the padding. On
/// iOS 26 the settings button is `SettingsToolbarButton` inside the bar's toolbar instead — living
/// inside the bar's own hit-testing hierarchy rather than layered over it, and picking up native
/// Liquid Glass bar-button styling. On iPhone Duo this draws the gear outside the pages on every OS
/// (`RootTabView`), for both root tabs, as a Liquid Glass circle on iOS 26: down the vertical bar's
/// column, or beside the status UI's corner block.
struct HomeSettingsButton: View {
    let action: () -> Void

    var body: some View {
        ScrimIconButton(systemImage: "gearshape", accessibilityLabel: "Settings", action: action)
            .accessibilityIdentifier("settings-button")
    }
}

/// The settings gear inside an iOS 26 navigation bar's toolbar (`HomeNavigationBar`,
/// `ProfileNavigationBar`): lives in the bar's own hit-testing hierarchy and picks up native Liquid
/// Glass bar-button styling.
struct SettingsToolbarButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "gearshape")
        }
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("settings-button")
    }
}

/// The gallery filter entry point: All Items / Favorites / a specific album. Dimmed and
/// disabled without library access, the same way `CameraCaptureView`'s `formatMenu` disables
/// itself while recording — there is nothing for it to filter, and a Favorites tap that
/// silently changes nothing would be worse than an unavailable control.
///
/// Placed by `HomeNavigationBar` just before the settings gear at the band's trailing end,
/// which picks the `Placement` for the OS: a real `ToolbarItem` on iOS 26 (in the bar's own
/// hit-testing hierarchy, native Liquid Glass styling applied automatically) or a
/// manually-styled corner overlay pre-26 (no system glass to anchor to, same reasoning as
/// `HomeSettingsButton`; the overlay row supplies the padding). On iPhone Duo it sits beside the
/// gear outside the pages instead (`RootTabView`). Not `ScrimIconButton` for the
/// drawn glyph: `Menu`'s `label` closure needs a bare glyph rather than a nested `Button`,
/// the same reason `formatMenu` doesn't use it either — mirrors `ScrimIconButton`'s look so it
/// still reads as the same control family.
struct GalleryFilterButton: View {
    enum Placement {
        case toolbar
        case overlay
        /// Among the root controls `RootTabView` draws outside the pages on iPhone Duo, beside the
        /// gear `HomeSettingsButton` draws there: glass on iOS 26, the overlay's scrim before, the
        /// same as `ScrimIconButton`'s default style.
        case rootControls
    }

    @ObservedObject var viewModel: VideoLibraryViewModel
    let placement: Placement

    var body: some View {
        menu
            .opacity(viewModel.authorization.canReadLibrary ? 1 : 0.4)
            .disabled(!viewModel.authorization.canReadLibrary)
            .accessibilityLabel("Filter")
            // The filled-vs-outline glyph below is a purely visual signal; this carries the
            // same state into the accessibility tree, the same convention TrimSliderView's
            // handles use for a control whose state must never depend only on its shape.
            .accessibilityValue(viewModel.filter.label)
            .accessibilityIdentifier("gallery-filter-button")
    }

    private var menu: some View {
        Menu {
            filterRow(.all)
            filterRow(.favorites)
            if !viewModel.albums.isEmpty {
                Menu {
                    ForEach(viewModel.albums, id: \.localIdentifier) { album in
                        filterRow(.album(album))
                    }
                } label: {
                    checkableLabel(albumRowTitle, isSelected: isAlbumSelected)
                }
            }
        } label: {
            glyph
        }
    }

    @ViewBuilder
    private var glyph: some View {
        // .fill for an active (non-.all) filter -- the same outline/filled convention
        // Photos' own filter control and SF Symbols' own "selected" pattern use -- so a
        // filtered grid with real results (not just the zero-match empty state) still
        // shows that a filter is on. Without this the glyph is byte-identical whether 20
        // of 300 videos are showing or all of them are.
        let image = Image(systemName: viewModel.filter == .all
            ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            .font(.body.weight(.semibold))
        switch placement {
        case .toolbar:
            // No manual background: the system paints the native Liquid Glass bar-button
            // circle behind a plain toolbar glyph.
            image
        case .overlay:
            image
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.4), in: Circle())
        case .rootControls:
            let circle = image
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
            if #available(iOS 26.0, *) {
                circle.glassEffect(in: Circle())
            } else {
                circle.background(.black.opacity(0.4), in: Circle())
            }
        }
    }

    private func filterRow(_ filter: GalleryFilter) -> some View {
        Button {
            viewModel.selectFilter(filter)
        } label: {
            checkableLabel(filter.label, isSelected: viewModel.filter == filter)
        }
    }

    @ViewBuilder
    private func checkableLabel(_ title: String, isSelected: Bool) -> some View {
        if isSelected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private var isAlbumSelected: Bool {
        if case .album = viewModel.filter { return true }
        return false
    }

    private var albumRowTitle: String {
        isAlbumSelected ? "Album: \(viewModel.filter.label)" : "Album"
    }
}

/// A root page's title row: the "Turnip" wordmark image (mark + text baked into one asset), leading
/// in a nav-bar-height band — on Home, one whose trailing end `HomeNavigationBar` fills with the
/// filter and settings controls. Scroll content (not a nav bar title) so it scrolls away with the
/// page under it (docs/UIUX.md), on Home and on the Profile alike, so the two pages' headers line
/// up across the swipe between them. Internal so the Profile and the DEBUG screenshot harness can
/// render it exactly as Home does.
struct HomeHeader: View {
    private static let logoHeight: CGFloat = 36
    private static let rowHeight: CGFloat = 44

    var body: some View {
        Image("TitleLogo")
            .resizable()
            .scaledToFit()
            .frame(height: Self.logoHeight)
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
            .padding(.horizontal)
            .accessibilityLabel("Turnip")
            .accessibilityAddTraits(.isHeader)
    }
}

/// The grid plus its decorations: a "select more" banner under limited access, and a bottom
/// banner with a cancel button while a tapped video is being fetched. An ordinary full-screen
/// scrollable grid, newest videos first — no landing/reveal state — led by a camera tile, which
/// stays when there's no video to show, so recording one is always a tap away.
struct VideoGalleryView: View {
    @ObservedObject var viewModel: VideoLibraryViewModel
    /// The identifier of the video currently expanded (`HomeView.currentIdentifier(for:)`) —
    /// that tile hides rather than un-rendering, the same reasoning as `ClipCard.isHidden`:
    /// `HomeExpansionContainer`'s flying card stands in at this tile's
    /// exact frame, so hiding avoids any grid reflow underneath it.
    let hiddenAssetIdentifier: String?
    /// Whether the expansion cover is presented over this grid. The grid shows through the
    /// cover while its card flies, so nothing here may change in response to the tap's own
    /// resolution meanwhile: the tiles aren't disabled (a disabled plain button dims its
    /// label, and a grid that dims under the flight and un-dims when the resolve lands reads
    /// as a flicker) and the resolution banner stays down (the cover's own resolving state
    /// shows the same progress). The
    /// cover already blocks input, so neither guard is needed while it's up.
    var isCovered = false
    /// Opens the camera, from the grid's first tile.
    let onCameraTapped: () -> Void
    /// Opens the expansion on this asset, passing its already-decoded thumbnail (nil if the
    /// tile hasn't finished its own first decode yet) so the presenter can fly open from
    /// exactly here without a second image request.
    let onTileTapped: (PHAsset, UIImage?) -> Void
    /// Reopens a draft from the Drafts section above the grid, with its tile's poster.
    let onDraftTapped: (Draft, UIImage?) -> Void
    let onThumbnailLoaded: (String, UIImage) -> Void
    /// Mirrors what's been reported through `onThumbnailLoaded`, kept locally too so a tap can
    /// read the tapped tile's own thumbnail synchronously rather than round-tripping through
    /// `HomeView`'s copy.
    @State private var thumbnailCache: [String: UIImage] = [:]
    /// The identifier the grid last auto-scrolled to recenter, so the scroll-to-current-tile
    /// effect below can tell a tap's own initial resolve (skip — the tile's already on screen)
    /// from a real browse to a different one (recenter).
    @State private var lastScrolledIdentifier: String?

    var body: some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if viewModel.authorization == .limited {
                    LimitedAccessBanner(selectMore: viewModel.presentLimitedLibraryPicker)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !isCovered {
                    if viewModel.hasSpinachSelection || viewModel.spinachResolution != nil {
                        SpinachSelectionBar(
                            selectedCount: viewModel.selectedSpinachIdentifiers.count,
                            canPatch: viewModel.canStartSpinachPatch,
                            resolution: viewModel.spinachResolution,
                            onClear: viewModel.clearSpinachSelection,
                            onPatch: viewModel.startSpinachPatch,
                            onCancelResolution: viewModel.cancelSpinachResolution
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if let resolution = viewModel.resolution {
                        ResolutionBanner(resolution: resolution, cancel: viewModel.cancelSelection)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.2), value: viewModel.hasSpinachSelection)
    }

    @ViewBuilder
    private var content: some View {
        if !viewModel.hasLoaded {
            // Not yet the same thing as "no videos" — the first fetch hasn't run.
            VStack(spacing: 0) {
                Color.clear.frame(height: ScreenHeaderMetrics.itemRowHeight)
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            // Even with no videos: the camera tile leads the grid, and the empty state explains
            // under it.
            GeometryReader { geometry in
                grid(columns: GalleryGrid.columns(forWidth: geometry.size.width))
            }
        }
    }

    private func grid(columns: [GridItem]) -> some View {
        let isSpinach = viewModel.galleryMode == .spinach
        return ScrollViewReader { scrollProxy in
            ScrollView {
                // Reserves the header band's height so the first row sits clear of
                // `HomeNavigationBar`'s leading mode toggle and trailing controls at rest.
                Color.clear.frame(height: ScreenHeaderMetrics.itemRowHeight)
                if isSpinach && viewModel.selectedSpinachIdentifiers.isEmpty && !viewModel.videos.isEmpty {
                    spinachSelectionHint
                } else if !isSpinach && !viewModel.videos.isEmpty {
                    turnipSelectionHint
                }
                if !isSpinach {
                    DraftsSection(
                        drafts: viewModel.drafts,
                        columns: columns,
                        hiddenAssetIdentifier: hiddenAssetIdentifier,
                        isDisabled: viewModel.resolution != nil && !isCovered,
                        onTapped: onDraftTapped,
                        onThumbnailLoaded: onThumbnailLoaded)
                }
                LazyVGrid(columns: columns, spacing: GalleryGrid.spacing) {
                    if !isSpinach {
                        // Disabled while a tapped video resolves, like the video tiles: the cover
                        // that resolve opens would land over the camera.
                        GalleryCameraTile(action: onCameraTapped)
                            .disabled(viewModel.resolution != nil && !isCovered)
                    }
                    ForEach(
                        Array(viewModel.videos.enumerated()), id: \.element.localIdentifier
                    ) { index, asset in
                        tile(for: asset, index: index, isSpinach: isSpinach)
                    }
                }
                // The floating tab bar overlays this screen rather than reserving its own
                // safe-area space, so without this the bottom row would end up permanently
                // stuck underneath it. The empty state keeps it clear instead, when it's there.
                .floatingTabBarClearance(!viewModel.videos.isEmpty && !viewModel.hasSpinachSelection)
                if viewModel.videos.isEmpty {
                    emptyState
                        .floatingTabBarClearance()
                }
            }
            // The grid announces its count when VoiceOver enters it — a VoiceOver user
            // otherwise has no sense of how many videos they're swiping through. The
            // ScrollView must be declared an accessibility container: a label on a
            // non-element container is never announced on entry.
            .accessibilityElement(children: .contain)
            .accessibilityLabel(gridAccessibilityLabel)
            .accessibilityIdentifier("video-grid")
            .onChange(of: viewModel.path.last?.assetIdentifier) { identifier in
                guard let identifier else {
                    lastScrolledIdentifier = nil
                    return
                }
                defer { lastScrolledIdentifier = identifier }
                // Skip the very first landing (a tap's own initial resolve): that tile is
                // already on screen — it's why it was tappable — so recentering it here is
                // both needless and visible, since it fires the instant resolution completes,
                // which for a local video can be well before `HomeExpansionContainer`'s scrim
                // has covered enough of the grid to hide a full-width re-center jump. Only an
                // actual swipe-to-browse landing on a *different* tile (`lastScrolledIdentifier`
                // already set, to the previous video) needs the grid recentered on it — Photos
                // scrolls its grid the same way, behind the one-up, per the research this
                // feature was built from.
                guard lastScrolledIdentifier != nil else { return }
                withTransaction(Transaction(animation: nil)) {
                    scrollProxy.scrollTo(identifier, anchor: .center)
                }
            }
        }
    }

    private func tile(for asset: PHAsset, index: Int, isSpinach: Bool) -> some View {
        let isBusy = (viewModel.resolution != nil || viewModel.spinachResolution != nil) && !isCovered
        return Button {
            onTileTapped(asset, thumbnailCache[asset.localIdentifier])
        } label: {
            VideoTileView(
                asset: asset,
                thumbnails: viewModel.thumbnails,
                revision: viewModel.thumbnails.revision(for: asset),
                isResolving: viewModel.isResolving(asset),
                downloadProgress: viewModel.downloadProgress(for: asset),
                onImageLoaded: { image in
                    guard let image else { return }
                    thumbnailCache[asset.localIdentifier] = image
                    onThumbnailLoaded(asset.localIdentifier, image)
                },
                showsSelectionBadge: isSpinach,
                selectionOrder: isSpinach ? viewModel.spinachSelectionOrder(for: asset.localIdentifier) : nil
            )
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .opacity(asset.localIdentifier == hiddenAssetIdentifier ? 0 : 1)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: VideoTileFramePreferenceKey.self,
                    value: [asset.localIdentifier: proxy.frame(in: .global)])
            }
        )
        .onAppear { viewModel.tileAppeared(at: index) }
    }

    private var spinachSelectionHint: some View {
        Text("Select videos to patch together")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.bottom, 4)
            .accessibilityIdentifier("spinach-selection-hint")
    }

    private var turnipSelectionHint: some View {
        Text("Select a video to snip & create clips")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.bottom, 4)
            .accessibilityIdentifier("turnip-selection-hint")
    }

    /// "1 video" / "N videos", announced on entering the grid. Kept as a separate property
    /// (rather than inline) so the singular/plural branch is visible and greppable.
    private var gridAccessibilityLabel: String {
        let count = viewModel.videos.count
        if count == 1 {
            return String(localized: "1 video")
        }
        return String(localized: "\(count) videos")
    }

    /// A filter matching nothing must not read as an empty library — a user with hundreds of
    /// videos and none favorited would otherwise see "No videos" / "Record a tricking session",
    /// which is simply false. Checked ahead of the access-driven branch below: a filter picked
    /// under `.limited` access can still be the reason nothing shows, not just the access level.
    @ViewBuilder
    private var emptyState: some View {
        if viewModel.filter != .all {
            StatusStateView(
                systemImage: "line.3.horizontal.decrease.circle",
                title: "No matches",
                message: "No videos match \"\(viewModel.filter.label)\"."
            ) {
                Button("Clear Filter") { viewModel.selectFilter(.all) }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 8)
                    .accessibilityIdentifier("clear-gallery-filter")
            }
            .frame(maxWidth: .infinity)
        } else {
            StatusStateView(
                systemImage: "video.slash",
                title: viewModel.authorization == .limited ? "No videos selected" : "No videos",
                message: viewModel.authorization == .limited
                    ? "Turnip can only see the videos you choose. Select some, or record one, to get started."
                    : "Record a tricking session with the camera, and it'll show up here."
            )
            .frame(maxWidth: .infinity)
        }
    }
}

private struct LimitedAccessBanner: View {
    let selectMore: () -> Void

    var body: some View {
        HStack {
            Text("Turnip can only see the videos you've selected.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Select More…", action: selectMore)
                .font(.footnote.weight(.semibold))
                .accessibilityIdentifier("select-more-videos")
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
        .accessibilityIdentifier("limited-access-banner")
    }
}

private struct ResolutionBanner: View {
    let resolution: VideoLibraryViewModel.Resolution
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            VStack(alignment: .leading, spacing: 2) {
                Text(resolution.statusTitle)
                    .font(.subheadline)
                if let progress = resolution.downloadProgress {
                    ProgressView(value: progress)
                }
            }
            Spacer()
            Button("Cancel", role: .cancel, action: cancel)
                .accessibilityIdentifier("cancel-video-resolution")
        }
        .padding()
        .background(.bar)
        .accessibilityIdentifier("resolution-banner")
    }
}

/// Denied / restricted empty state. There's no picker fallback once Home is the gallery, so the
/// only way forward is Settings — unless a restriction means Settings can't help either.
struct PhotosAccessDeniedView: View {
    let restricted: Bool

    var body: some View {
        AccessDeniedStateView(
            systemImage: "photo.on.rectangle.angled",
            title: "Turnip needs access to your videos",
            // One literal, not a `+` concatenation: a concatenated pair would type as
            // `String`, and this parameter is a `LocalizedStringKey`. The `\` joins the
            // lines without a newline, so the rendered sentence is unchanged.
            message: restricted
                ? "Photos access is restricted on this device, so Turnip can't show your videos."
                : """
                Turnip finds and trims tricks in recordings from your Photos library. \
                Allow access in Settings to get started.
                """,
            restricted: restricted,
            openSettingsIdentifier: "open-settings")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("photos-access-denied")
    }
}

/// A root page's nav bar — Home's and the Profile's: present, transparent, visually empty, and
/// taking no space. On iOS 26 a scroll view's top scroll-edge glass — the soft blur that keeps the
/// status bar legible over tiles scrolling beneath it — is only drawn by a navigation bar that has
/// content, and only blurs (rather than merely dimming) when that content is text. A hidden bar,
/// an empty title, `scrollEdgeEffectStyle` on the scroll view, and a `safeAreaBar`
/// standing in for the bar all leave the status bar dead sharp; a clear color or a
/// `hidden()` text as the principal item gets a dim gradient with no blur; a
/// whitespace title draws stray glyphs. A fully transparent title text is the
/// "content" that makes UIKit draw the real blur, with the bar's own background hidden
/// so nothing else shows. The bar still reserves its band
/// in the safe area, so the content gets that band back: it ignores the top safe area
/// and re-adds only the status bar's share as an inset. The wordmark header (`HomeHeader`) then
/// sits directly under the status bar at rest — in the grid and in the non-scrolling states
/// alike, so it doesn't jump when the grid replaces the loading state — and the glass
/// fades in over the band only once content scrolls under it. Pre-26 the bar is hidden outright.
///
/// The Profile's root adds the settings gear (`ProfileNavigationBar`); Home's adds filter and
/// settings (`HomeNavigationBar`). Internal so the DEBUG screenshot harness and previews match.
struct WordmarkNavigationBar: ViewModifier {
    /// Whether the scroll content has moved up past its rest position. With the header
    /// sitting inside the bar's band at rest, UIKit considers the content "under the
    /// bar" from the start and would draw the glass over the wordmark before any scroll;
    /// the effect is held hidden until the content actually moves.
    @State private var isScrolled = false

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            GeometryReader { proxy in
                content
                    // A GeometryReader lays its child out top-leading; filling it keeps a
                    // lone spinner (the not-yet-determined state) centered.
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        Color.clear.frame(
                            height: max(proxy.safeAreaInsets.top - ScreenHeaderMetrics.barHeight, 0))
                    }
                    .ignoresSafeArea(.container, edges: .top)
            }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top > 0.5
                } action: { _, scrolled in
                    isScrolled = scrolled
                }
                .scrollEdgeEffectHidden(!isScrolled, for: .top)
                // Inline, or the root bar lays out for a large title and reserves that
                // band too.
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        // The wordmark header already announces "Turnip" as the screen's
                        // header, so this stays out of the accessibility and hit-testing trees.
                        Text("Turnip")
                            .opacity(0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        } else {
            content
                .toolbar(.hidden, for: .navigationBar)
        }
    }
}

/// Home's nav bar: the root pages' wordmark bar (`WordmarkNavigationBar`), plus the leading
/// Turnip/Spinach mode toggle (when `showsModeToggle` is true) and the trailing filter and
/// settings controls — since where they can live depends on the same OS split as the glass
/// itself: on iOS 26 they're real `ToolbarItem`s in this same bar — at the title's level at rest,
/// riding the bar's own scroll-edge glass once scrolled, and reachable because they're part of
/// the bar's hit-testing hierarchy rather than layered under it. Pre-26 the bar is hidden
/// outright (no glass to anchor a toolbar item to), so they fall back to manually-styled corner
/// overlays instead. On iPhone Duo `RootTabView` draws the trailing controls outside the pages
/// (`rootTopControlsOutsidePages`), so the bar leaves those out while keeping the leading mode
/// toggle. Internal so the DEBUG screenshot harness and previews match.
struct HomeNavigationBar: ViewModifier {
    /// The gap between the two pre-26 overlay controls — the same spacing Camera's own
    /// corner-control row uses.
    private static let overlaySpacing: CGFloat = 12

    @ObservedObject var viewModel: VideoLibraryViewModel
    let showSettings: () -> Void
    var showsModeToggle = false
    @Environment(\.rootTopControlsOutsidePages) private var controlsOutsidePages

    /// Only the controls come and go as the root takes them over — folding, unfolding or turning
    /// the phone changes that — never the branch the page itself sits in, so the grid keeps its
    /// scroll position.
    func body(content: Content) -> some View {
        let bar = content.modifier(WordmarkNavigationBar())
        if #available(iOS 26.0, *) {
            bar.toolbar {
                if showsModeToggle {
                    ToolbarItem(placement: .topBarLeading) {
                        GalleryModeToggleButton(
                            mode: viewModel.galleryMode,
                            placement: .toolbar,
                            onToggle: viewModel.toggleGalleryMode
                        )
                    }
                }
                if !controlsOutsidePages {
                    // Filter first, then the gear, as two separate items: adjacent trailing
                    // items share one glass capsule by default on iOS 26, and the fixed
                    // spacer between them is what splits that into two circles — the same
                    // two circles the pre-26 overlay row below draws.
                    ToolbarItem(placement: .topBarTrailing) {
                        GalleryFilterButton(viewModel: viewModel, placement: .toolbar)
                    }
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    ToolbarItem(placement: .topBarTrailing) {
                        SettingsToolbarButton(action: showSettings)
                    }
                }
            }
        } else {
            bar
                .overlay(alignment: .topLeading) {
                    if showsModeToggle {
                        GalleryModeToggleButton(
                            mode: viewModel.galleryMode,
                            placement: .overlay,
                            onToggle: viewModel.toggleGalleryMode
                        )
                        .screenHeaderItemPlacement(hangsFromStatusBar: false)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if !controlsOutsidePages {
                        HStack(spacing: Self.overlaySpacing) {
                            GalleryFilterButton(viewModel: viewModel, placement: .overlay)
                            HomeSettingsButton(action: showSettings)
                        }
                        // The same placement every other bar-less screen's corner controls use,
                        // but level with the wordmark header's row (laid out from the safe-area
                        // top as content) rather than where a bar's items would hang.
                        .screenHeaderItemPlacement(hangsFromStatusBar: false)
                    }
                }
        }
    }
}

#Preview("Denied") {
    NavigationStack {
        VStack(spacing: 0) {
            HomeHeader()
            PhotosAccessDeniedView(restricted: false)
        }
        .modifier(HomeNavigationBar(
            viewModel: VideoLibraryViewModel(authorization: .denied(restricted: false)),
            showSettings: {}))
    }
    .preferredColorScheme(.dark)
}

#Preview("Restricted") {
    NavigationStack {
        VStack(spacing: 0) {
            HomeHeader()
            PhotosAccessDeniedView(restricted: true)
        }
        .modifier(HomeNavigationBar(
            viewModel: VideoLibraryViewModel(authorization: .denied(restricted: true)),
            showSettings: {}))
    }
    .preferredColorScheme(.dark)
}
