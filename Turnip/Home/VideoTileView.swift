import Photos
import SwiftUI

/// One square cell in the Home grid: cached thumbnail, duration badge, and — while this tile's
/// video is being fetched — a progress overlay (a determinate ring during an iCloud download, a
/// spinner otherwise).
///
/// Inputs are deliberately narrow (`isResolving` / `downloadProgress` rather than the whole
/// in-flight resolution) so an iCloud progress tick only invalidates the tile that is downloading.
struct VideoTileView: View {
    let asset: PHAsset
    let thumbnails: ThumbnailLoader
    /// Changes when this asset's content changed in Photos. The grid keys tiles on
    /// `localIdentifier`, which survives an edit, so the view keeps its `@State image` across the
    /// change and this is the only signal that the image is stale.
    let revision: Int
    let isResolving: Bool
    let downloadProgress: Double?
    /// Reports this tile's own decoded thumbnail as it changes, so `HomeExpansionContainer`'s
    /// flying card can show the exact same image the tile is already displaying instead of
    /// requesting a second decode of its own. `nil` for callers that don't need it.
    var onImageLoaded: ((UIImage?) -> Void)?
    /// True in Spinach mode, showing a selection ring / numbered badge on every video tile.
    var showsSelectionBadge = false
    /// 1-based sequence number when selected in Spinach mode, or `nil` when unselected.
    var selectionOrder: Int?

    private static let spinachGreen = Color(red: 0.188, green: 0.820, blue: 0.345)

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    /// True while `image` is the low-quality first delivery. A tile that scrolls away before the
    /// final image arrives must be allowed to request again when it comes back.
    @State private var imageIsDegraded = false
    @State private var requestID: PHImageRequestID?
    /// The revision the image on screen was decoded for. A replacement request that is cancelled
    /// before it delivers leaves an image that is stale but looks final, so the appearance path has
    /// to stay open until this catches up with `revision`.
    @State private var loadedRevision = 0
    /// Identifies the request whose delivery is allowed to write state. A cancelled request still
    /// calls its handler, and that late callback must not touch what a newer request now owns.
    @State private var requestToken = 0

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color(.secondarySystemFill)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            // This view is a `Button` label (`VideoGalleryView.tile(for:index:)`), and
            // a Button's tap region follows its label's bounds — which, for a
            // `scaledToFill` thumbnail, extend past what `.clipped()` draws whenever
            // the source isn't square. That overflow still hit-tests even though it
            // isn't drawn, so a later tile in the grid can end up with an earlier
            // tile's overflow sitting on top of it. Pinning the shape here to the
            // drawn square is the same fix `ClipCard` uses for its media layer.
            .contentShape(Rectangle())
            .onAppear { load(targetSize: proxy.size) }
            .onChange(of: revision) { _ in load(targetSize: proxy.size, replacingCurrentImage: true) }
            .onDisappear(perform: cancel)
        }
        .aspectRatio(1, contentMode: .fit)
        .overlay(alignment: .bottomTrailing) { durationBadge }
        .overlay(alignment: .topTrailing) {
            if showsSelectionBadge {
                selectionBadge
            }
        }
        .overlay {
            if selectionOrder != nil {
                Rectangle()
                    .strokeBorder(Self.spinachGreen, lineWidth: 3)
            }
        }
        .overlay { if isResolving { resolvingOverlay } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityAddTraits(selectionOrder != nil ? [.isButton, .isSelected] : .isButton)
        // Stable identifier for a future UI-test target. The Photos `localIdentifier`
        // is stable per asset, so the identifier survives edits.
        .accessibilityIdentifier("video-tile-\(asset.localIdentifier)")
    }

    private var selectionBadge: some View {
        ZStack {
            if let selectionOrder {
                Circle()
                    .fill(Self.spinachGreen)
                Text("\(selectionOrder)")
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.black)
            } else {
                Circle()
                    .fill(Color.black.opacity(0.42))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5))
            }
        }
        .frame(width: 24, height: 24)
        .padding(6)
    }

    private var durationBadge: some View {
        Text(VideoDurationFormatter.string(from: asset.duration))
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .lineLimit(1)
            // At the largest accessibility text sizes the badge would otherwise
            // truncate to an ellipsis; shrink-to-fit keeps the duration readable.
            .minimumScaleFactor(0.5)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            // Scrim, not shadow: white text sits on arbitrary video frames, so contrast needs a
            // guaranteed backdrop rather than a glow that assumes a dark frame. Black at 60% over
            // a worst-case white frame blends to roughly #666, which against white clears 4.5:1.
            .background(Capsule().fill(.black.opacity(0.6)))
            .padding(4)
    }

    private var resolvingOverlay: some View {
        ZStack {
            Color.black.opacity(0.5)
            if let downloadProgress {
                ProgressRing(progress: downloadProgress)
                    .frame(width: 36, height: 36)
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
    }

    private var accessibilityDescription: String {
        Self.accessibilityLabel(
            spokenDuration: VideoDurationFormatter.accessibilityString(from: asset.duration),
            creationDate: asset.creationDate,
            isResolving: isResolving,
            selectionOrder: selectionOrder
        )
    }

    /// The VoiceOver label for a tile, as one localized string: "Video, 12 seconds,
    /// Sep 4, 2026 at 3:04 PM", plus ", loading" while the tile's video is resolving or
    /// ", selected number N" when selected in Spinach mode.
    ///
    /// Static and pure so tests can assert the exact announced wording without constructing a
    /// `PHAsset`. The label is the accessibility contract, and a wording regression here is
    /// silent — nothing crashes, VoiceOver just says the wrong thing — so it gets a test like
    /// any other behavior. One interpolated string (rather than joined parts) so a translator
    /// can reorder the whole announcement for their language's word order.
    static func accessibilityLabel(
        spokenDuration: String,
        creationDate: Date?,
        isResolving: Bool,
        selectionOrder: Int? = nil
    ) -> String {
        let base: String
        if let creationDate {
            let dateString = creationDate.formatted(date: .abbreviated, time: .shortened)
            if isResolving {
                base = String(localized: "Video, \(spokenDuration), \(dateString), loading")
            } else {
                base = String(localized: "Video, \(spokenDuration), \(dateString)")
            }
        } else if isResolving {
            base = String(localized: "Video, \(spokenDuration), loading")
        } else {
            base = String(localized: "Video, \(spokenDuration)")
        }
        if let selectionOrder {
            return String(localized: "\(base), selected \(selectionOrder)")
        }
        return base
    }

    // MARK: - Thumbnail loading

    // Every parameter is one piece of tile state the decision reads; grouping them behind a struct
    // would move the same six values without reducing what a caller supplies.
    // swiftlint:disable function_parameter_count
    /// Whether a request should be issued for a tile in this state.
    ///
    /// The invariant is that the appearance path stays open until a final delivery for the current
    /// revision has landed — an image left over from an earlier revision looks indistinguishable
    /// from a finished one, and nothing else would ever replace it.
    static func shouldRequestImage(
        hasImage: Bool,
        imageIsDegraded: Bool,
        hasRequestInFlight: Bool,
        loadedRevision: Int,
        revision: Int,
        replacingCurrentImage: Bool
    ) -> Bool {
        if replacingCurrentImage {
            return true
        }
        if hasRequestInFlight {
            return false
        }
        return !hasImage || imageIsDegraded || loadedRevision != revision
    }
    // swiftlint:enable function_parameter_count

    /// Whether a delivery puts the requested revision on screen. A final callback that carried no
    /// image — a failed iCloud fetch, say — ends the request without changing what is drawn, so the
    /// revision on screen is still the previous one and the appearance path has to stay open.
    static func deliveryLoadsRevision(hasResult: Bool, isDegraded: Bool) -> Bool {
        hasResult && !isDegraded
    }

    /// `replacingCurrentImage` re-requests over a final image, which the appearance path must never
    /// do; the old image stays on screen until the new decode lands, rather than flashing empty.
    private func load(targetSize: CGSize, replacingCurrentImage: Bool = false) {
        guard Self.shouldRequestImage(
            hasImage: image != nil,
            imageIsDegraded: imageIsDegraded,
            hasRequestInFlight: requestID != nil,
            loadedRevision: loadedRevision,
            revision: revision,
            replacingCurrentImage: replacingCurrentImage
        ) else { return }
        if replacingCurrentImage {
            cancel()
        }
        let pixelSize = ThumbnailLoader.pixelSize(for: targetSize, scale: displayScale)

        requestToken += 1
        let token = requestToken
        let requestedRevision = revision
        var finished = false
        let id = thumbnails.requestImage(for: asset, pixelSize: pixelSize) { result, isDegraded in
            guard token == requestToken else { return }
            // Opportunistic delivery may call back twice (degraded, then final); keep whichever is latest.
            if let result {
                image = result
                imageIsDegraded = isDegraded
                onImageLoaded?(result)
            }
            if Self.deliveryLoadsRevision(hasResult: result != nil, isDegraded: isDegraded) {
                loadedRevision = requestedRevision
            }
            if !isDegraded {
                finished = true
                requestID = nil
            }
        }
        // A cache hit delivers the final image synchronously, before `requestImage` returns; don't
        // record an ID for a request that has already finished.
        if !finished {
            requestID = id
        }
    }

    private func cancel() {
        if let requestID {
            thumbnails.cancel(requestID)
        }
        requestID = nil
        requestToken += 1
    }
}

/// Every visible tile's own on-screen frame (global space), keyed by `PHAsset.localIdentifier`
/// — `HomeExpansionContainer` reads this live so a close lands on whichever tile is current,
/// including after `ProcessingView`'s own swipe-to-browse moves to a neighbor. Merges on
/// collision by taking the latest report: a tile's own `GeometryReader` re-reports on every
/// layout pass, so the newest value is always the right one.
struct VideoTileFramePreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// iOS has no determinate circular `ProgressView` style, so draw one.
private struct ProgressRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.3), lineWidth: 3)
            Circle()
                .trim(from: 0, to: min(max(progress, 0), 1))
                .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.2), value: progress)
        }
    }
}
