import AVFoundation
import Foundation

/// The hand-off from Home to the Processing screen, which consumes the picked video.
///
/// Carries the resolved `AVURLAsset` rather than a bare file URL. For ordinary Photos videos the
/// asset points into the Photos container, and it is the object PhotoKit handed back that carries
/// read access to that file; a fresh `AVURLAsset(url:)` on the same path is not guaranteed to open.
/// PhotoKit still stays out of the pipeline — consumers see AVFoundation, not `PHAsset`.
///
/// `Hashable` so it can be a `NavigationStack` path element. `Sendable` because `AVURLAsset` is
/// (`NS_SWIFT_SENDABLE`), so the value can cross into the off-main pipeline.
struct SelectedVideo: Hashable, Sendable {
    /// `PHAsset.localIdentifier` of the source, kept so later screens can re-fetch metadata or
    /// write results back next to the original; a draft's own identifier for a draft.
    let assetIdentifier: String
    /// Readable asset. For ordinary Photos videos this is what PhotoKit returned; for compositions
    /// (slow-motion, edited) it wraps a temp-file export — see `PhotoVideoResolver`.
    let asset: AVURLAsset
    let duration: TimeInterval
    /// Clips already detected for this video (with the frames they were scored from), when the
    /// camera scored it live while it was being recorded (docs/LIVE_POSE.md). Home lands such a
    /// video on the clip list directly; nil means nothing has analyzed it yet and Home goes to
    /// Processing.
    var detectedClips: DetectedClips?
    /// The pose frames the camera did score, when it scored this take live but not all of it.
    /// Processing then analyzes only what they miss (`PoseBackfill`). Nil when `detectedClips`
    /// is set, and for a video no live pass ever saw.
    var partialPose: PartialPoseFrames?
    /// The draft this is (`DraftStore`), for a camera take not in Photos; `nil` for a video in
    /// Photos. `assetIdentifier` is then the draft's own (`Draft.assetIdentifier`), and `asset` reads
    /// its take from the app's storage.
    var draftID: UUID?
    /// The clips a draft reopened from Home's Drafts row was left with, which Clip List starts from
    /// in place of `detectedClips`' own; `nil` for anything else.
    var draftClips: [ClipListItem]?
}
