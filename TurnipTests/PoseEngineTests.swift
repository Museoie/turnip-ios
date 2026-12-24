import CoreVideo
import XCTest
@testable import Turnip

final class PoseEngineTests: XCTestCase {
    func testMoveNetEngineIdentifierMatchesFarmAndMLContract() {
        XCTAssertEqual(MoveNetMultiPoseModel.engineIdentifier, "movenet-mp-lightning-384")
    }

    func testPoseEngineExistentialDispatchesInference() async throws {
        let expected = [
            DetectedPerson(
                score: 0.9,
                box: NormalizedRect(minX: 0.2, maxX: 0.6, minY: 0.1, maxY: 0.9),
                keypoints: [])
        ]
        let engine: any PoseEngine = StubPoseEngine(
            engineIdentifier: "stub-engine",
            people: expected)

        XCTAssertEqual(engine.engineIdentifier, "stub-engine")
        let dummyMapping = LetterboxMapping(
            scale: 1,
            offsetX: 0,
            offsetY: 0,
            inputSize: CGSize(width: 320, height: 320),
            sourceExtent: CGRect(x: 0, y: 0, width: 320, height: 320))
        let input = PoseModelInput(tensor: Data(), mapping: dummyMapping)
        let result = try await engine.runInference(on: input)
        XCTAssertEqual(result, expected)
    }
}

private actor StubPoseEngine: PoseEngine {
    nonisolated let engineIdentifier: String
    nonisolated let inputPreparer = PoseInputPreparer(longSide: 384)
    private let people: [DetectedPerson]

    init(engineIdentifier: String, people: [DetectedPerson]) {
        self.engineIdentifier = engineIdentifier
        self.people = people
    }

    func runInference(on pixelBuffer: CVPixelBuffer) throws -> [DetectedPerson] {
        people
    }

    func runInference(on input: PoseModelInput) throws -> [DetectedPerson] {
        people
    }
}
