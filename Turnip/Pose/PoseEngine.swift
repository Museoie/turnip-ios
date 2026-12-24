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
///
/// Defaults to RTMPose-t (`rtmpose-t-256x192`); set `TURNIP_POSE_ENGINE=movenet` (or
/// `movenet-mp-lightning-384`) in the process environment to fall back to `MoveNetMultiPoseModel`.
enum PoseEngineLoader {
    static let environmentKey = "TURNIP_POSE_ENGINE"

    static func resolveEngineIdentifier(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        switch environment[environmentKey]?.lowercased() {
        case "movenet", MoveNetMultiPoseModel.engineIdentifier:
            return MoveNetMultiPoseModel.engineIdentifier
        default:
            return RTMPoseModel.engineIdentifier
        }
    }

    static var activeEngineIdentifier: String {
        resolveEngineIdentifier()
    }

    nonisolated static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> any PoseEngine {
        if resolveEngineIdentifier(environment: environment) == RTMPoseModel.engineIdentifier {
            return try await RTMPoseModel.load()
        }
        return try await MoveNetMultiPoseModel.load()
    }
}
