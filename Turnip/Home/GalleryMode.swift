import Foundation

/// Which workflow the Gallery tab is currently in: standard Turnip single-video clip creation,
/// or Spinach ("spin" + "patch") multi-video selection for stitching clips into a collage video.
enum GalleryMode: String, Equatable, Sendable {
    case turnip
    case spinach

    /// The opposite mode, used by the header toggle.
    var toggled: GalleryMode {
        switch self {
        case .turnip: return .spinach
        case .spinach: return .turnip
        }
    }

    var displayName: String {
        switch self {
        case .turnip: return "Turnip"
        case .spinach: return "Spinach"
        }
    }
}
