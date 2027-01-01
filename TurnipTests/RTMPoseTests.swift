import CoreGraphics
import Foundation
import XCTest
@testable import Turnip

final class RTMPoseTests: XCTestCase {
    func testRTMDetDecodeFiltersSuppressesCapsAndUnletterboxes() throws {
        // 4 anchors: #0 (0.8), #1 overlapping #0 (0.7 -> suppressed), #2 separate at boundary (0.3),
        // #3 below threshold (0.29).
        let boxes: [Float] = [
            10, 20, 110, 220,
            12, 22, 110, 220,
            200, 10, 260, 110,
            0, 0, 50, 50
        ]
        let scores: [Float] = [0.8, 0.7, 0.3, 0.29]
        let kept = try RTMDetDecoder.decode(
            boxes: boxes, scores: scores, letterboxRatio: 0.5,
            scoreThreshold: 0.3, iouThreshold: 0.6, maxPeople: 6)

        XCTAssertEqual(kept.count, 2)
        XCTAssertEqual(kept[0].score, 0.8, accuracy: 1e-6)
        XCTAssertEqual(kept[0].box.minX, 20, accuracy: 1e-4)
        XCTAssertEqual(kept[0].box.minY, 40, accuracy: 1e-4)
        XCTAssertEqual(kept[0].box.width, 200, accuracy: 1e-4)
        XCTAssertEqual(kept[0].box.height, 400, accuracy: 1e-4)
        XCTAssertEqual(kept[1].score, 0.3, accuracy: 1e-6)

        let capped = try RTMDetDecoder.decode(
            boxes: boxes, scores: scores, letterboxRatio: 0.5,
            scoreThreshold: 0.3, iouThreshold: 0.6, maxPeople: 1)
        XCTAssertEqual(capped.count, 1)
        XCTAssertEqual(capped[0].score, 0.8, accuracy: 1e-6)
    }

    func testRTMDetDecodeSuppressesNestedSubBoxesButKeepsOccludedBystander() throws {
        // #0: full-body athlete [0, 0, 100, 200] (area 20,000, score 0.85)
        // #1: shifted partial overlap [33, 0, 133, 200] (IoU = 0.504 > 0.45, containment = 0.67 <= 0.75) -> suppressed
        // #2: nested leg sub-box [10, 120, 90, 200] (area 6,400, IoU = 0.32 <= 0.45, containment = 1.0 > 0.75)
        //     -> suppressed as a sub-box of the same person
        // #3: tiny occluded background bystander [40, 100, 55, 130] (area 450, containment = 1.0, IoU = 0.0225 <= 0.15)
        //     -> kept because the IoU floor protects small background people
        let boxes: [Float] = [
            0, 0, 100, 200,
            33, 0, 133, 200,
            10, 120, 90, 200,
            40, 100, 55, 130
        ]
        let scores: [Float] = [0.85, 0.50, 0.35, 0.32]
        let kept = try RTMDetDecoder.decode(boxes: boxes, scores: scores, letterboxRatio: 1.0)

        XCTAssertEqual(kept.count, 2)
        XCTAssertEqual(kept[0].score, 0.85, accuracy: 1e-6)
        XCTAssertEqual(kept[1].score, 0.32, accuracy: 1e-6)
    }

    func testSimCCBoxToCenterScaleAndDecodeRoundTrip() throws {
        let box = CGRect(x: 100, y: 200, width: 80, height: 160)
        let geometry = SimCCDecoder.boxToCenterScale(box)
        XCTAssertEqual(geometry.center.x, 140, accuracy: 1e-4)
        XCTAssertEqual(geometry.center.y, 280, accuracy: 1e-4)
        // height = 160 * 1.25 = 200; width expanded to 200 * (192 / 256) = 150.
        XCTAssertEqual(geometry.scale.height, 200, accuracy: 1e-4)
        XCTAssertEqual(geometry.scale.width, 150, accuracy: 1e-4)

        // Center of model input (96, 128) maps back to geometry.center (140, 280).
        let centerFrame = SimCCDecoder.inputToFrame(CGPoint(x: 96, y: 128), geometry: geometry)
        XCTAssertEqual(centerFrame.x, 140, accuracy: 1e-4)
        XCTAssertEqual(centerFrame.y, 280, accuracy: 1e-4)

        var simccX = [Float](repeating: 0, count: SimCCDecoder.keypointCount * SimCCDecoder.simccXBins)
        var simccY = [Float](repeating: 0, count: SimCCDecoder.keypointCount * SimCCDecoder.simccYBins)
        // Joint 0 (nose): peak at xBin = 192 (input x = 96), yBin = 256 (input y = 128), score = 0.5 * (4 + 6) = 5.
        simccX[192] = 4.0
        simccY[256] = 6.0

        let calibration = PoseScoreCalibration(
            engine: "rtmpose-t",
            joints: ["nose": .init(x: [0, 5, 10], y: [0, 0.8, 1.0])])
        let keypoints = try SimCCDecoder.decode(
            simccX: simccX,
            simccY: simccY,
            geometry: geometry,
            frameSize: CGSize(width: 280, height: 560),
            calibration: calibration)

        XCTAssertEqual(keypoints.count, 17)
        XCTAssertEqual(keypoints[0].name, "nose")
        XCTAssertEqual(keypoints[0].x, 0.5, accuracy: 1e-4)
        XCTAssertEqual(keypoints[0].y, 0.5, accuracy: 1e-4)
        XCTAssertEqual(keypoints[0].confidence, 0.8, accuracy: 1e-4)
    }

    func testPoseScoreCalibrationInterpolatesClampsAndDecodesJSON() throws {
        let json = Data("""
        {
          "schema_version": 1,
          "engine": "rtmpose-t",
          "joints": {
            "nose": { "x": [0.0, 2.0, 6.0], "y": [0.1, 0.5, 0.9] }
          }
        }
        """.utf8)
        let cal = try PoseScoreCalibration(json: json)
        XCTAssertEqual(cal.calibrate(score: -1.0, forJoint: "nose"), 0.1, accuracy: 1e-6)
        XCTAssertEqual(cal.calibrate(score: 1.0, forJoint: "nose"), 0.3, accuracy: 1e-6)
        XCTAssertEqual(cal.calibrate(score: 4.0, forJoint: "nose"), 0.7, accuracy: 1e-6)
        XCTAssertEqual(cal.calibrate(score: 9.0, forJoint: "nose"), 0.9, accuracy: 1e-6)
        XCTAssertEqual(cal.calibrate(score: 0.42, forJoint: "left_ankle"), 0.42, accuracy: 1e-6)
    }

    func testPoseEngineLoaderAndRTMPoseShapeValidation() throws {
        XCTAssertEqual(
            PoseEngineLoader.resolveEngineIdentifier(environment: [:]),
            RTMPoseModel.engineIdentifier)
        XCTAssertEqual(
            PoseEngineLoader.resolveEngineIdentifier(environment: ["TURNIP_POSE_ENGINE": "rtmpose-t"]),
            RTMPoseModel.engineIdentifier)
        XCTAssertEqual(
            PoseEngineLoader.resolveEngineIdentifier(environment: ["TURNIP_POSE_ENGINE": "movenet"]),
            MoveNetMultiPoseModel.engineIdentifier)
        XCTAssertEqual(
            PoseEngineLoader.resolveEngineIdentifier(
                environment: ["TURNIP_POSE_ENGINE": MoveNetMultiPoseModel.engineIdentifier]),
            MoveNetMultiPoseModel.engineIdentifier)

        try RTMPoseModel.validateShape(
            [1, 320, 320, 3], expected: RTMDetDecoder.expectedInputShape,
            modelName: RTMPoseModel.detectorResource, tensorName: "input")
        XCTAssertThrowsError(
            try RTMPoseModel.validateShape(
                [1, 640, 640, 3], expected: RTMDetDecoder.expectedInputShape,
                modelName: RTMPoseModel.detectorResource, tensorName: "input"))
    }

    func testSourceRegistrationEncodesPoseEngineAndManifestGatesOnPoseEngine() throws {
        let req = SourceRegistrationRequest(
            videoID: String(repeating: "a", count: 64),
            sourceKey: "key",
            frameCount: 30,
            sampleRate: 10,
            poseEngine: RTMPoseModel.engineIdentifier)
        let encoded = try JSONEncoder().encode(req)
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(dict["pose_engine"] as? String, "rtmpose-t-256x192")

        let legacyManifest = try ModelUpdateManifest(json: Data("""
        {
          "version": "trick-v1.0",
          "url": "https://example.test/model.zip",
          "sha256": "\(String(repeating: "a", count: 64))"
        }
        """.utf8))
        XCTAssertTrue(legacyManifest.admits(poseEngine: MoveNetMultiPoseModel.engineIdentifier))
        XCTAssertTrue(legacyManifest.admits(poseEngine: RTMPoseModel.engineIdentifier))

        let gatedManifest = try ModelUpdateManifest(json: Data("""
        {
          "version": "trick-v1.1",
          "url": "https://example.test/model.zip",
          "sha256": "\(String(repeating: "a", count: 64))",
          "input_desc": { "pose_engine": ["movenet-mp-lightning-384"] }
        }
        """.utf8))
        XCTAssertTrue(gatedManifest.admits(poseEngine: MoveNetMultiPoseModel.engineIdentifier))
        XCTAssertFalse(gatedManifest.admits(poseEngine: RTMPoseModel.engineIdentifier))
    }
}
