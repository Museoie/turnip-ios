import AVFoundation

/// A still of a draft's take, where a video in Photos has its Photos thumbnail.
enum TakePoster {
    /// The frame `fraction` of the way into `asset`, upright, no larger than `maxPixelSize`.
    static func image(of asset: AVAsset, at fraction: Double = 0, maxPixelSize: CGSize) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxPixelSize
        var time = CMTime.zero
        if fraction > 0, let seconds = try? await asset.load(.duration).seconds, seconds.isFinite {
            time = CMTime(seconds: seconds * fraction, preferredTimescale: 600)
        }
        return try? await generator.image(at: time).image
    }
}
