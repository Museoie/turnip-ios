import SwiftUI

/// The Gallery tab's top-leading brand toggle between Turnip (single-video clip creation) and
/// Spinach (multi-video patching).
///
/// Placed by `HomeNavigationBar` at the leading end of the header band — inside
/// `ToolbarItem(placement: .topBarLeading)` on iOS 26+ (living in the navigation bar's own
/// hit-testing hierarchy so `UINavigationBar` never swallows taps, and picking up native Liquid
/// Glass styling) and as a matching top-leading overlay pre-26 (where the nav bar is hidden).
struct GalleryModeToggleButton: View {
    enum Placement {
        case toolbar
        case overlay
    }

    let mode: GalleryMode
    let placement: Placement
    let onToggle: () -> Void

    /// Aspect ratios of `TitleLogo.png` (2818x868) and `SpinachTitleLogo.png` (1293x376), pinned
    /// explicitly so `UIBarButtonItem` always measures a non-zero fitting width inside a toolbar.
    private static let turnipLogoAspectRatio: CGFloat = 2818.0 / 868.0
    private static let spinachLogoAspectRatio: CGFloat = 1293.0 / 376.0
    private static let toolbarLogoHeight: CGFloat = 22
    private static let overlayLogoHeight: CGFloat = 26
    private static let rowHeight: CGFloat = 44
    /// Vibrant spinach emerald accent matching the Spinach mark.
    private static let spinachColor = Color(red: 0.188, green: 0.820, blue: 0.345)
    /// Turnip's magenta-pink mark accent.
    private static let turnipColor = Color(red: 0.855, green: 0.255, blue: 0.596)

    var body: some View {
        switch placement {
        case .toolbar:
            Button(action: onToggle) {
                labelContent(logoHeight: Self.toolbarLogoHeight)
                    .padding(.horizontal, 2)
                    .fixedSize()
            }
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint(accessibilityHint)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("gallery-mode-toggle")
        case .overlay:
            Button(action: onToggle) {
                labelContent(logoHeight: Self.overlayLogoHeight)
                    .padding(.horizontal, 10)
                    .frame(minHeight: Self.rowHeight)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                (mode == .spinach ? Self.spinachColor : Color.white).opacity(
                                    mode == .spinach ? 0.5 : 0.16
                                ),
                                lineWidth: 1
                            )
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint(accessibilityHint)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("gallery-mode-toggle")
        }
    }

    private func labelContent(logoHeight: CGFloat) -> some View {
        let aspectRatio = mode == .turnip
            ? Self.turnipLogoAspectRatio
            : Self.spinachLogoAspectRatio
        return HStack(spacing: 6) {
            Image(mode == .turnip ? "TitleLogo" : "SpinachTitleLogo")
                .renderingMode(.original)
                .resizable()
                .aspectRatio(aspectRatio, contentMode: .fit)
                .frame(height: logoHeight)
                .id(mode)
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            modeIndicator
        }
        .accessibilityHidden(true)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: mode)
    }

    private var accessibilityLabel: String {
        switch mode {
        case .turnip:
            return String(localized: "Turnip mode")
        case .spinach:
            return String(localized: "Spinach mode")
        }
    }

    private var accessibilityHint: String {
        mode == .turnip
            ? String(localized: "Switch to Spinach mode to select multiple videos and patch them together")
            : String(localized: "Switch back to Turnip mode for single-video clip creation")
    }

    /// Compact two-dot switch pill beside the wordmark so the logo immediately reads as a
    /// two-state toggle without competing horizontally with Home's trailing filter and settings
    /// buttons on narrower screens.
    private var modeIndicator: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(mode == .turnip ? Self.turnipColor : Color.white.opacity(0.28))
                .frame(width: 6, height: 6)
            Circle()
                .fill(mode == .spinach ? Self.spinachColor : Color.white.opacity(0.28))
                .frame(width: 6, height: 6)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.35), in: Capsule())
    }
}
