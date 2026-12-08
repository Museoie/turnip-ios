import AVFoundation

/// A still of a draft's take, where a video in Photos has its Photos thumbnail.
enum TakePoster {
    /// The last decode asked for; the next one starts once it ends.
    @MainActor private static var queue: Task<Void, Never>?

    /// The frame `fraction` of the way into `asset`, upright, no larger than `maxPixelSize`.
    ///
    /// One decode at a time, in the order asked, as `ClipThumbnailLoader` decodes: first frames
    /// decoded side by side can come back all zeros, a solid green tile, on the simulator at least.
    @MainActor
    static func image(of asset: AVAsset, at fraction: Double = 0, maxPixelSize: CGSize) async -> CGImage? {
        let previous = queue
        let decode = Task {
            await previous?.value
            return await frame(of: asset, at: fraction, maxPixelSize: maxPixelSize)
        }
        queue = Task { _ = await decode.value }
        return await decode.value
    }

    private static func frame(of asset: AVAsset, at fraction: Double, maxPixelSize: CGSize) async -> CGImage? {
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
