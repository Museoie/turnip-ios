import CoreVideo
import Foundation

/// Runs multi-person 2D pose estimation on video frames (17 COCO keypoints per person,
/// frame-normalized to [0, 1] in display orientation).
///
/// Conforming engines are `Actor`s so inference calls are serialized off the main thread and
/// safely `Sendable` across the file-processing pipeline (`ProcessingPipeline`) and the live
/// camera path (`CameraCaptureViewModel`).
protocol PoseEngine: Actor {
    /// Stable identifier recorded on contributed sources (`sources.pose_engine`) and matched
    /// against trick-model manifests (`input_desc.pose_engine`).
    nonisolated var engineIdentifier: String { get }

    /// Reduces a pixel buffer to a `PoseModelInput` off the actor so the live capture path can
    /// preprocess on its own queue and only cross into the actor for inference.
    nonisolated var inputPreparer: PoseInputPreparer { get }

    /// Preprocesses on the actor, then infers. Used by the file-based processing path.
    func runInference(on pixelBuffer: CVPixelBuffer) throws -> [DetectedPerson]

    /// Runs inference on an already-prepared input and returns frame-normalized people.
    func runInference(on input: PoseModelInput) throws -> [DetectedPerson]
}

/// Loads the active on-device pose engine off the main thread.
enum PoseEngineLoader {
    nonisolated static func load() async throws -> any PoseEngine {
        try await MoveNetMultiPoseModel.load()
    }
}
