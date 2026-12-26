import SwiftUI

/// The Gallery tab's top-leading brand toggle between Turnip (single-video clip creation) and
/// Spinach (multi-video patching). Replaces the static `HomeHeader` logo on Home while keeping
/// the same row height and horizontal alignment so Home's trailing filter/settings controls and
/// Profile's header stay visually lined up.
struct GalleryModeHeader: View {
    let mode: GalleryMode
    let onToggle: () -> Void

    private static let logoHeight: CGFloat = 30
    private static let rowHeight: CGFloat = 44
    /// Vibrant spinach emerald accent matching the Spinach mark.
    private static let spinachColor = Color(red: 0.188, green: 0.820, blue: 0.345)
    /// Turnip's magenta-pink mark accent.
    private static let turnipColor = Color(red: 0.855, green: 0.255, blue: 0.596)

    var body: some View {
        HStack {
            Button(action: onToggle) {
                toggleLabel
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint(
                mode == .turnip
                    ? "Switch to Spinach mode to select multiple videos and patch them together"
                    : "Switch back to Turnip mode for single-video clip creation"
            )
            .accessibilityAddTraits([.isButton, .isHeader])
            .accessibilityIdentifier("gallery-mode-toggle")
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
        .padding(.horizontal)
    }

    private var accessibilityLabel: String {
        switch mode {
        case .turnip:
            return String(localized: "Turnip mode")
        case .spinach:
            return String(localized: "Spinach mode")
        }
    }

    @ViewBuilder
    private var toggleLabel: some View {
        let content = HStack(spacing: 10) {
            Image(mode == .turnip ? "TitleLogo" : "SpinachTitleLogo")
                .resizable()
                .scaledToFit()
                .frame(height: Self.logoHeight)
                .id(mode)
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            modeIndicator
        }
        .padding(.leading, 10)
        .padding(.trailing, 10)
        .frame(minHeight: Self.rowHeight)
        .contentShape(Capsule())
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: mode)

        if #available(iOS 26.0, *) {
            content.glassEffect(in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(
                            (mode == .spinach ? Self.spinachColor : Color.white).opacity(
                                mode == .spinach ? 0.5 : 0.16),
                            lineWidth: 1
                        )
                )
        }
    }

    /// Compact two-dot switch pill beside the wordmark so the logo immediately reads as a
    /// two-state toggle without competing horizontally with Home's trailing filter and settings
    /// buttons on narrower screens.
    private var modeIndicator: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(mode == .turnip ? Self.turnipColor : Color.white.opacity(0.28))
                .frame(width: 7, height: 7)
            Circle()
                .fill(mode == .spinach ? Self.spinachColor : Color.white.opacity(0.28))
                .frame(width: 7, height: 7)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.35), in: Capsule())
    }
}
