import CoreGraphics
import Foundation

/// Pure geometry math for stitching multiple clips of potentially different resolutions and
/// orientations onto one shared output canvas without stretching or cropping off the athlete.
enum SpinachExportGeometry {
    /// Maximum long-edge dimension for stitched Spinach exports (Full HD 1080p), keeping multi-clip
    /// compositions fast and well within hardware H.264 encoder memory limits.
    static let maxLongEdge: CGFloat = 1920
    /// Fallback output size when a reference clip reports degenerate dimensions.
    static let fallbackSize = CGSize(width: 1080, height: 1920)

    /// Computes the shared even-pixel output canvas size from the first clip's upright displayed
    /// size, preserving its aspect ratio without upscaling and capping the long edge at
    /// `maxLongEdge`.
    static func outputSize(forReferenceDisplaySize referenceSize: CGSize) -> CGSize {
        guard referenceSize.width.isFinite, referenceSize.height.isFinite,
              referenceSize.width > 0, referenceSize.height > 0
        else { return fallbackSize }

        let longEdge = max(referenceSize.width, referenceSize.height)
        let scale = longEdge > maxLongEdge ? maxLongEdge / longEdge : 1
        let width = evenDimension(referenceSize.width * scale)
        let height = evenDimension(referenceSize.height * scale)
        return CGSize(width: width, height: height)
    }

    /// Computes the `AVMutableVideoCompositionLayerInstruction` transform that uprights one
    /// source video track (`naturalSize` + `preferredTransform`) and aspect-fits it centered inside
    /// `outputSize` (letterboxed/pillarboxed in black when aspect ratios differ).
    static func aspectFitTransform(
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform,
        outputSize: CGSize
    ) -> CGAffineTransform {
        let geometry = VideoTrackGeometry(
            naturalSize: naturalSize,
            preferredTransform: preferredTransform
        )
        let displayed = geometry.displayedSize
        guard displayed.width > 0, displayed.height > 0,
              outputSize.width > 0, outputSize.height > 0
        else { return geometry.uprightTransform }

        let scale = min(outputSize.width / displayed.width, outputSize.height / displayed.height)
        let offsetX = (outputSize.width - displayed.width * scale) / 2
        let offsetY = (outputSize.height - displayed.height * scale) / 2
        return geometry.uprightTransform
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: offsetX, y: offsetY))
    }

    /// Rounds `value` to the nearest positive even integer (at least 2) required by H.264.
    static func evenDimension(_ value: CGFloat) -> CGFloat {
        guard value.isFinite, value > 0 else { return 2 }
        let rounded = Int((value / 2).rounded()) * 2
        return CGFloat(max(2, rounded))
    }
}
