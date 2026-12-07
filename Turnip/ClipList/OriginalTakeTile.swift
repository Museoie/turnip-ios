import SwiftUI

/// A draft's Original tile on Clip List (`docs/UIUX.md` § "Clip List"): the take itself, first in
/// the grid, which Save Clips saves to Photos along with the clips only while it is on Keep. A tap
/// switches between Keep and Discard, Discard to start with; once Save Clips has saved anything of
/// the draft the choice holds. It shows a frame of the take rather than playing it: the whole take
/// would loop beside clips a few seconds long.
struct OriginalTakeTile: View {
    @ObservedObject var viewModel: ClipListViewModel
    let side: CGFloat
    /// Dimmed and inert while the grid selects clips, which the original isn't one of.
    let isSelecting: Bool

    @State private var poster: CGImage?
    @Environment(\.displayScale) private var displayScale

    private static let badgeDiameter: CGFloat = 32

    private var isSaved: Bool { viewModel.originalAssetID != nil }
    private var keeps: Bool { viewModel.keepsOriginal || isSaved }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: viewModel.toggleKeepsOriginal) {
                tile
            }
            .buttonStyle(.plain)
            .disabled(isSelecting || !viewModel.canChangeKeepsOriginal)
            caption
        }
        .opacity(isSelecting ? 0.4 : 1)
        .animation(.easeInOut(duration: 0.2), value: keeps)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ClipListAccessibility.originalLabel)
        .accessibilityValue(ClipListAccessibility.originalValue(keeps: keeps, isSaved: isSaved))
        .accessibilityHint(
            viewModel.canChangeKeepsOriginal && !isSelecting ? ClipListAccessibility.originalHint(keeps: keeps) : "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if !isSelecting { viewModel.toggleKeepsOriginal() } }
        .accessibilityIdentifier("clip-list-original")
        .task(id: side) {
            // A little way into the take, past a start that is usually someone walking away from
            // the phone; twice the side, so the frame's short side still fills the square.
            let pixelSide = side * displayScale * 2
            poster = await TakePoster.image(
                of: viewModel.sourceAsset, at: 0.25, maxPixelSize: CGSize(width: pixelSide, height: pixelSide))
        }
    }

    private var tile: some View {
        ZStack {
            Color(.secondarySystemBackground)
            if let poster {
                Image(decorative: poster, scale: displayScale)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    // Discard reads as the take going away: the frame fades back.
                    .opacity(keeps ? 1 : 0.45)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(alignment: .topLeading) { badge }
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }

    /// Green with a check while the take is kept, as a saved clip's badge is; a trash can on a dark
    /// circle while it goes.
    private var badge: some View {
        ZStack {
            Circle().fill(keeps ? Color.green : Color.black.opacity(0.55))
            Image(systemName: keeps ? "checkmark" : "trash")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
        }
        .frame(width: Self.badgeDiameter, height: Self.badgeDiameter)
        .padding(8)
        .allowsHitTesting(false)
    }

    /// "Original", then what Save Clips does with it, on one line under the tile like a clip's
    /// length and names.
    private var caption: some View {
        HStack(spacing: 4) {
            Text("Original")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(stateLabel)
                .font(.caption.weight(.semibold))
                .foregroundStyle(keeps ? Color.white : Color.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(keeps ? Color.green : Color(.tertiarySystemFill)))
        }
        .lineLimit(1)
        .frame(width: side, alignment: .leading)
    }

    private var stateLabel: LocalizedStringKey {
        if isSaved { return "Saved" }
        return keeps ? "Keep" : "Discard"
    }
}
