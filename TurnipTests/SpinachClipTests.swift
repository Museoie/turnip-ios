import XCTest
@testable import Turnip

final class SpinachClipTests: XCTestCase {
    func testClampedWindowFitsWithinShorterClip() {
        let clamped = SpinachClip.clampedWindow(
            requestedStart: 0.5,
            requestedEnd: 4.0,
            duration: 2.0
        )
        XCTAssertEqual(clamped.startTime, 0.5, accuracy: 1e-6)
        XCTAssertEqual(clamped.endTime, 2.0, accuracy: 1e-6)
    }

    func testClampedWindowPreservesMinimumDurationWhenStartPastClipLength() {
        let clamped = SpinachClip.clampedWindow(
            requestedStart: 3.5,
            requestedEnd: 5.0,
            duration: 2.0,
            minimumDuration: 0.2
        )
        XCTAssertEqual(clamped.startTime, 1.8, accuracy: 1e-6)
        XCTAssertEqual(clamped.endTime, 2.0, accuracy: 1e-6)
    }

    func testClampedWindowHandlesClipShorterThanMinimumDuration() {
        let clamped = SpinachClip.clampedWindow(
            requestedStart: 0.0,
            requestedEnd: 0.05,
            duration: 0.1,
            minimumDuration: 0.2
        )
        XCTAssertEqual(clamped.startTime, 0.0, accuracy: 1e-6)
        XCTAssertEqual(clamped.endTime, 0.1, accuracy: 1e-6)
    }

    func testSingleClipTrimStartAndEndRespectMinimumDuration() {
        let clip = SpinachClip(
            assetIdentifier: "a",
            sourceDuration: 4.0,
            window: TrickWindow(startTime: 1.0, endTime: 3.0)
        )
        let pushedStart = clip.trimmingStart(to: 2.95)
        XCTAssertEqual(pushedStart.startTime, 2.8, accuracy: 1e-6)
        XCTAssertEqual(pushedStart.endTime, 3.0, accuracy: 1e-6)

        let pushedEnd = clip.trimmingEnd(to: 1.05)
        XCTAssertEqual(pushedEnd.startTime, 1.0, accuracy: 1e-6)
        XCTAssertEqual(pushedEnd.endTime, 1.2, accuracy: 1e-6)
    }

    func testSegmentOffsetsAndSourcePositionMapping() {
        let clips = [
            SpinachClip(
                assetIdentifier: "a",
                sourceDuration: 5.0,
                window: TrickWindow(startTime: 1.0, endTime: 2.5)
            ),
            SpinachClip(
                assetIdentifier: "b",
                sourceDuration: 4.0,
                window: TrickWindow(startTime: 0.5, endTime: 3.0)
            )
        ]

        XCTAssertEqual(SpinachClip.segmentOffsets(for: clips), [0.0, 1.5])
        XCTAssertEqual(SpinachClip.totalDuration(for: clips), 4.0, accuracy: 1e-6)

        let first = SpinachClip.sourcePosition(atCompositionTime: 0.75, in: clips)
        XCTAssertEqual(first?.index, 0)
        XCTAssertEqual(first?.sourceTime ?? -1, 1.75, accuracy: 1e-6)

        let second = SpinachClip.sourcePosition(atCompositionTime: 2.0, in: clips)
        XCTAssertEqual(second?.index, 1)
        XCTAssertEqual(second?.sourceTime ?? -1, 1.0, accuracy: 1e-6)
    }
}
