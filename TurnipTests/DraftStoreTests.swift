import XCTest
@testable import Turnip

/// The clock a store under test reads, moved by hand.
private final class TestClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

final class DraftStoreTests: XCTestCase {
    private var directory: URL!
    private let clock = TestClock()

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("turnip-drafts-test-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    @MainActor
    private func makeStore() -> DraftStore {
        DraftStore(directory: directory, now: { [clock] in clock.now })
    }

    /// A stand-in take: not a movie, so its duration reads as zero and the draft is recorded "now".
    private func makeTake() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("take-\(UUID().uuidString).mov")
        try Data("take".utf8).write(to: url)
        return url
    }

    private func folderExists(_ draft: Draft) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(draft.id.uuidString).path)
    }

    // MARK: - Making a draft

    @MainActor
    func testADraftTakesTheTakeOutOfWhereTheCameraWroteIt() async throws {
        let store = makeStore()
        let take = try makeTake()

        let draft = try await store.create(movingTakeAt: take)

        XCTAssertFalse(FileManager.default.fileExists(atPath: take.path))
        let videoURL = try XCTUnwrap(store.videoURL(for: draft.id))
        XCTAssertEqual(try Data(contentsOf: videoURL), Data("take".utf8))
        XCTAssertEqual(store.drafts, [draft])
        XCTAssertEqual(draft.recordedAt, clock.now)
        XCTAssertFalse(draft.keepsOriginal, "Discard is the Original tile's default")
        XCTAssertNil(draft.clips)
    }

    /// With no storage to keep it in, the take stays where it was, for the camera to put in Photos.
    @MainActor
    func testWithNoStorageTheTakeStaysWhereItWas() async throws {
        let store = DraftStore(directory: nil, now: { [clock] in clock.now })
        let take = try makeTake()

        do {
            _ = try await store.create(movingTakeAt: take)
            XCTFail("Expected no draft")
        } catch {
            XCTAssertEqual(error as? DraftStoreError, .noStorage)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.path))
        try? FileManager.default.removeItem(at: take)
    }

    // MARK: - A day

    @MainActor
    func testADraftIsKeptForADayAfterItWasRecorded() async throws {
        let store = makeStore()
        let draft = try await store.create(movingTakeAt: makeTake())

        clock.now = draft.recordedAt.addingTimeInterval(Draft.lifetime - 1)
        store.purgeExpired()
        XCTAssertEqual(store.drafts, [draft])
        XCTAssertTrue(folderExists(draft))

        clock.now = draft.recordedAt.addingTimeInterval(Draft.lifetime)
        store.purgeExpired()
        XCTAssertEqual(store.drafts, [])
        XCTAssertFalse(folderExists(draft))
    }

    /// A draft on screen as its day ends isn't pulled out from under the screen: it goes as the
    /// screen closes.
    @MainActor
    func testADraftOpenOnScreenOutlivesItsDayUntilItsScreenCloses() async throws {
        let store = makeStore()
        let draft = try await store.create(movingTakeAt: makeTake())
        store.open(draft.id)

        clock.now = draft.recordedAt.addingTimeInterval(Draft.lifetime + 60)
        store.purgeExpired()
        XCTAssertTrue(folderExists(draft))
        XCTAssertNotNil(store.draft(draft.id))

        store.close(draft.id)
        XCTAssertFalse(folderExists(draft))
        XCTAssertNil(store.draft(draft.id))
    }

    @MainActor
    func testAStillFreshDraftOutlivesItsScreen() async throws {
        let store = makeStore()
        let draft = try await store.create(movingTakeAt: makeTake())
        store.open(draft.id)

        store.close(draft.id)

        XCTAssertTrue(folderExists(draft))
        XCTAssertEqual(store.drafts, [draft])
    }

    // MARK: - Finishing

    @MainActor
    func testAFinishedDraftGoesAtOnceWhenNoScreenIsOnIt() async throws {
        let store = makeStore()
        let draft = try await store.create(movingTakeAt: makeTake())

        store.finish(draft.id)

        XCTAssertEqual(store.drafts, [])
        XCTAssertFalse(folderExists(draft))
    }

    @MainActor
    func testAFinishedDraftLeavesTheRowAtOnceAndItsFilesAsItsScreenCloses() async throws {
        let store = makeStore()
        let draft = try await store.create(movingTakeAt: makeTake())
        store.open(draft.id)

        store.finish(draft.id)
        XCTAssertEqual(store.drafts, [])
        XCTAssertTrue(folderExists(draft), "The screen still plays the take")

        store.close(draft.id)
        XCTAssertFalse(folderExists(draft))
    }

    // MARK: - A kill

    /// What a kill leaves on disk is what the next launch finds: the clips as they were left, the
    /// Original tile's choice and what Save Clips already put in Photos.
    @MainActor
    func testTheNextLaunchFindsTheDraftAsItWasLeft() async throws {
        let store = makeStore()
        let draft = try await store.create(movingTakeAt: makeTake())
        let clip = ClipListItem(
            window: TrickWindow(startTime: 1, endTime: 3),
            cropRect: NormalizedRect(minX: 0.1, maxX: 0.9, minY: 0, maxY: 1),
            isSaved: true, names: [ClipName(name: "cork", origin: .typed)], isAutoDetected: true)
        store.update(draft.id) {
            $0.clips = [clip]
            $0.keepsOriginal = true
            $0.originalAssetID = "photos-original"
            $0.sourceAssetID = "photos-original"
            $0.exportAssetIDs = [clip.id: "photos-clip"]
        }

        let relaunched = makeStore()

        let reread = try XCTUnwrap(relaunched.draft(draft.id))
        XCTAssertEqual(reread, store.draft(draft.id))
        XCTAssertEqual(reread.clips, [clip])
        XCTAssertEqual(reread.exportAssetIDs[clip.id], "photos-clip")
        XCTAssertEqual(relaunched.drafts.map(\.id), [draft.id])
    }

    /// A finished draft the app was killed on before its screen closed, one past its day, and a
    /// folder with no take left in it all go as the app next starts.
    @MainActor
    func testTheNextLaunchDeletesWhatWasDoneWith() async throws {
        let store = makeStore()
        let expired = try await store.create(movingTakeAt: makeTake())
        clock.now = clock.now.addingTimeInterval(60)
        let finished = try await store.create(movingTakeAt: makeTake())
        store.open(finished.id)
        store.finish(finished.id)
        let takeless = try await store.create(movingTakeAt: makeTake())
        try FileManager.default.removeItem(at: XCTUnwrap(store.videoURL(for: takeless.id)))
        let kept = try await store.create(movingTakeAt: makeTake())
        clock.now = expired.recordedAt.addingTimeInterval(Draft.lifetime)

        let relaunched = makeStore()

        XCTAssertFalse(folderExists(expired))
        XCTAssertFalse(folderExists(finished))
        XCTAssertFalse(folderExists(takeless))
        XCTAssertTrue(folderExists(kept))
        XCTAssertEqual(relaunched.drafts.map(\.id), [kept.id])
    }

    @MainActor
    func testTheRowListsTheMostRecentlyRecordedFirst() async throws {
        let store = makeStore()
        let older = try await store.create(movingTakeAt: makeTake())
        clock.now = clock.now.addingTimeInterval(120)
        let newer = try await store.create(movingTakeAt: makeTake())

        XCTAssertEqual(store.drafts.map(\.id), [newer.id, older.id])
    }

    // MARK: - What a draft keeps

    /// Keypoints are kept as three numbers each under the model's own names, and read back to the
    /// same pose.
    func testAnAnalysisReadsBackToTheSamePose() throws {
        let keypoints = PoseKeypoint.names.enumerated().map { index, name in
            PoseKeypoint(name: name, y: Float(index) / 20, x: 0.5, confidence: 0.75)
        }
        let frame = PoseFrameResult(frameIndex: 12, timestamp: 0.4, keypoints: keypoints)
        let analysis = DraftAnalysis(
            poseFrames: [frame], people: [PoseTrack(id: 3, frames: [frame])], windowEmbeddings: [])

        let data = try JSONEncoder().encode(analysis)
        let reread = try JSONDecoder().decode(DraftAnalysis.self, from: data)

        XCTAssertEqual(
            String(bytes: data, encoding: .utf8)?.contains("\"n\""), false, "Default names aren't written")
        let rereadFrame = try XCTUnwrap(reread.poseFrames.first)
        XCTAssertEqual(rereadFrame.frameIndex, 12)
        XCTAssertEqual(rereadFrame.timestamp, 0.4)
        XCTAssertEqual(rereadFrame.keypoints.map(\.name), PoseKeypoint.names)
        XCTAssertEqual(rereadFrame.keypoints.map(\.y), keypoints.map(\.y))
        XCTAssertEqual(rereadFrame.keypoints.map(\.x), keypoints.map(\.x))
        XCTAssertEqual(rereadFrame.keypoints.map(\.confidence), keypoints.map(\.confidence))
        XCTAssertEqual(reread.people.map(\.id), [3])
        XCTAssertEqual(reread.people.first?.frames.first?.frameIndex, 12)
    }

    func testAPoseWithOtherNamesKeepsThem() throws {
        let frame = PoseFrameResult(
            frameIndex: 0, timestamp: 0,
            keypoints: [PoseKeypoint(name: "hip", y: 0.2, x: 0.3, confidence: 0.9)])

        let reread = try JSONDecoder().decode(PoseFrameResult.self, from: JSONEncoder().encode(frame))

        XCTAssertEqual(reread.keypoints.map(\.name), ["hip"])
        XCTAssertEqual(reread.keypoints.first?.x, 0.3)
    }

    func testAModelDescriptorKeepsItsComboSeparator() throws {
        var descriptor = TrickModelDescriptor(classes: ["background", "cork"], windowFrames: 32, windowStride: 4)
        descriptor.comboSeparator = "&"

        let reread = try JSONDecoder().decode(
            TrickModelDescriptor.self, from: JSONEncoder().encode(descriptor))

        XCTAssertEqual(reread.comboSeparator, "&")
        XCTAssertEqual(reread.classes, ["background", "cork"])
        XCTAssertEqual(reread.windowFrames, 32)
        XCTAssertEqual(reread.windowStride, 4)
    }

    // MARK: - The Drafts row

    func testATileSaysHowLongItsDraftHasLeft() {
        XCTAssertEqual(DraftTimeLeft.string(Draft.lifetime), "24h left")
        XCTAssertEqual(DraftTimeLeft.string(Draft.lifetime - 60), "23h left")
        XCTAssertEqual(DraftTimeLeft.string(3_600), "1h left")
        XCTAssertEqual(DraftTimeLeft.string(3_599), "1h left", "Rounded up to the minute")
        XCTAssertEqual(DraftTimeLeft.string(3_540), "59m left")
        XCTAssertEqual(DraftTimeLeft.string(30), "1m left")
        XCTAssertEqual(
            DraftTimeLeft.accessibilityLabel(spokenDuration: "42 seconds", timeLeft: 5 * 3_600),
            "Draft, 42 seconds, deleted in 5 hours")
        XCTAssertEqual(
            DraftTimeLeft.accessibilityLabel(spokenDuration: "1 minute", timeLeft: 60),
            "Draft, 1 minute, deleted in 1 minute")
    }
}
