import AVFoundation
import SwiftUI

/// Home's Drafts section (`docs/UIUX.md` § "Home"): the camera's takes not yet saved, above the
/// videos and in the grid's own columns, the most recent first. A tap reopens a draft where it was
/// left; a long press offers Delete Draft, which asks first. Each tile shows how long the draft has
/// left of its day. Nothing at all when there is no draft, the "Videos" heading under it included.
struct DraftsSection: View {
    @ObservedObject var drafts: DraftStore
    let columns: [GridItem]
    /// The draft the expansion cover stands in for, whose tile hides under the flying card as a
    /// video tile does (`VideoGalleryView.hiddenAssetIdentifier`).
    let hiddenAssetIdentifier: String?
    /// While a tapped video resolves, as the video tiles are.
    let isDisabled: Bool
    /// Opens the expansion on this draft, with the tile's own poster to fly open from.
    let onTapped: (Draft, UIImage?) -> Void
    let onThumbnailLoaded: (String, UIImage) -> Void

    @State private var thumbnails: [String: UIImage] = [:]
    @State private var pendingDeletion: Draft?

    var body: some View {
        // Nothing at all with no draft, so the grid sits under the wordmark as it always has.
        if !drafts.drafts.isEmpty {
            section
        }
    }

    private var section: some View {
        // A minute at a time, so each tile's time left counts down and a draft past its day leaves
        // the row on time, ahead of the purge that deletes its files as the app next comes back.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let shown = drafts.drafts.filter { $0.expiresAt > context.date }
            if !shown.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    heading("Drafts", detail: "Deleted a day after recording")
                    LazyVGrid(columns: columns, spacing: GalleryGrid.spacing) {
                        ForEach(shown) { draft in
                            tile(for: draft, now: context.date)
                        }
                    }
                    heading("Videos", detail: nil)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("drafts-section")
            }
        }
        .confirmationDialog(
            "Delete Draft?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { draft in
            Button("Delete Draft", role: .destructive) { drafts.finish(draft.id) }
        } message: { _ in
            Text("The video hasn't been saved to Photos.")
        }
    }

    private func heading(_ title: LocalizedStringKey, detail: LocalizedStringKey?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private func tile(for draft: Draft, now: Date) -> some View {
        Button {
            onTapped(draft, thumbnails[draft.assetIdentifier])
        } label: {
            DraftTileView(
                draft: draft,
                videoURL: drafts.videoURL(for: draft.id),
                now: now,
                onImageLoaded: { image in
                    thumbnails[draft.assetIdentifier] = image
                    onThumbnailLoaded(draft.assetIdentifier, image)
                })
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .contextMenu {
            Button(role: .destructive) {
                pendingDeletion = draft
            } label: {
                Label("Delete Draft", systemImage: "trash")
            }
        }
        .accessibilityAction(named: Text("Delete Draft")) { pendingDeletion = draft }
        .opacity(draft.assetIdentifier == hiddenAssetIdentifier ? 0 : 1)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: VideoTileFramePreferenceKey.self,
                    value: [draft.assetIdentifier: proxy.frame(in: .global)])
            }
        )
    }
}

/// One draft's square: the take's first frame, the frame Processing opens on, with its length at
/// the corner a video tile shows it and its time left at the opposite one.
private struct DraftTileView: View {
    let draft: Draft
    let videoURL: URL?
    let now: Date
    let onImageLoaded: (UIImage) -> Void

    @State private var image: UIImage?
    @Environment(\.displayScale) private var displayScale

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
            // The drawn square, not a `scaledToFill` frame's overflow, as `VideoTileView` does.
            .contentShape(Rectangle())
            .task(id: proxy.size.width) { await load(side: proxy.size.width) }
        }
        .aspectRatio(1, contentMode: .fit)
        .overlay(alignment: .topLeading) {
            badge(Label(DraftTimeLeft.string(draft.expiresAt.timeIntervalSince(now)), systemImage: "clock"))
        }
        .overlay(alignment: .bottomTrailing) {
            badge(Text(VideoDurationFormatter.string(from: draft.duration)))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DraftTimeLeft.accessibilityLabel(
            spokenDuration: VideoDurationFormatter.accessibilityString(from: draft.duration),
            timeLeft: draft.expiresAt.timeIntervalSince(now)))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("draft-tile-\(draft.id.uuidString)")
    }

    /// `VideoTileView`'s duration badge: white on a scrim, legible over any frame.
    private func badge(_ content: some View) -> some View {
        content
            .labelStyle(BadgeLabelStyle())
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(.black.opacity(0.6)))
            .padding(4)
    }

    /// Twice the side, so the frame's short side still fills the square.
    private func load(side: CGFloat) async {
        guard image == nil, side > 0, let videoURL else { return }
        let pixelSide = side * displayScale * 2
        guard let poster = await TakePoster.image(
            of: AVURLAsset(url: videoURL), maxPixelSize: CGSize(width: pixelSide, height: pixelSide))
        else { return }
        let loaded = UIImage(cgImage: poster)
        image = loaded
        onImageLoaded(loaded)
    }
}

private struct BadgeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) {
            configuration.icon
            configuration.title
        }
    }
}

/// How long a draft has left of its day, as its Drafts tile says it.
enum DraftTimeLeft {
    /// "23h left" down to the last hour, then "59m left" to "1m left".
    static func string(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int((max(interval, 0) / 60).rounded(.up)))
        if minutes >= 60 {
            return String(localized: "\(minutes / 60)h left")
        }
        return String(localized: "\(minutes)m left")
    }

    /// "Draft, 42 seconds, deleted in 23 hours": the tile's label, read whole so a translator can
    /// order it.
    static func accessibilityLabel(spokenDuration: String, timeLeft interval: TimeInterval) -> String {
        let minutes = max(1, Int((max(interval, 0) / 60).rounded(.up)))
        let spokenTimeLeft = minutes >= 60
            ? (minutes / 60 == 1 ? String(localized: "1 hour") : String(localized: "\(minutes / 60) hours"))
            : (minutes == 1 ? String(localized: "1 minute") : String(localized: "\(minutes) minutes"))
        return String(localized: "Draft, \(spokenDuration), deleted in \(spokenTimeLeft)")
    }
}
