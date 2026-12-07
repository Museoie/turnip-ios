import AVFoundation
import XCTest
@testable import Turnip

/// Home's side of a draft (`VideoLibraryViewModel`): opening a camera take's draft, reopening one
/// from the Drafts row where it was left, its trash, and its files going once it is done with.
@MainActor
final class VideoLibraryDraftTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("turnip-home-drafts-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func makeDraft(in store: DraftStore) async throws -> Draft {
        let take = FileManager.default.temporaryDirectory.appendingPathComponent("take-\(UUID().uuidString).mov")
        try Data("take".utf8).write(to: take)
        return try await store.create(movingTakeAt: take)
    }

    private func folderExists(_ draft: Draft) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(draft.id.uuidString).path)
    }

    /// Waits for a reopen's read of the draft's analysis to land the draft on `path`.
    private func waitForPath(_ model: VideoLibraryViewModel) async throws {
        for _ in 0..<200 where model.path.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(model.path.isEmpty, "The draft never opened")
    }

    private func clip(_ start: Double) -> ClipListItem {
        ClipListItem(
            window: TrickWindow(startTime: start, endTime: start + 2),
            cropRect: NormalizedRect(minX: 0, maxX: 1, minY: 0, maxY: 1))
    }

    func testATakeOpensAsItsDraftWithNothingToResolve() async throws {
        let store = DraftStore(directory: directory)
        let draft = try await makeDraft(in: store)
        let model = VideoLibraryViewModel(drafts: store, deleteVideos: { _ in })

        model.open(draft, detectedClips: nil, partialPose: nil)

        let video = try XCTUnwrap(model.path.last)
        XCTAssertEqual(video.draftID, draft.id)
        XCTAssertEqual(video.assetIdentifier, draft.assetIdentifier)
        XCTAssertEqual(video.asset.url, store.videoURL(for: draft.id))
        XCTAssertNil(video.detectedClips)
        XCTAssertNil(video.draftClips)
    }

    /// Leaving a draft keeps it; leaving one that is done with deletes it.
    func testLeavingADraftKeepsItUnlessItIsDoneWith() async throws {
        let store = DraftStore(directory: directory)
        let kept = try await makeDraft(in: store)
        let saved = try await makeDraft(in: store)
        let model = VideoLibraryViewModel(drafts: store, deleteVideos: { _ in })

        model.open(kept, detectedClips: nil, partialPose: nil)
        model.path = []
        model.open(saved, detectedClips: nil, partialPose: nil)
        store.finish(saved.id)
        XCTAssertTrue(folderExists(saved), "Still on screen")
        model.path = []

        XCTAssertTrue(folderExists(kept))
        XCTAssertFalse(folderExists(saved))
        XCTAssertEqual(store.drafts.map(\.id), [kept.id])
    }

    /// A draft's trash deletes the draft, never anything in Photos, and the screen leaves.
    func testTrashingADraftDeletesTheDraftAlone() async throws {
        let store = DraftStore(directory: directory)
        let draft = try await makeDraft(in: store)
        let photos = PhotosDeletions()
        let model = VideoLibraryViewModel(drafts: store, deleteVideos: { await photos.record($0) })
        model.open(draft, detectedClips: nil, partialPose: nil)
        let video = try XCTUnwrap(model.path.last)

        guard case .close = await model.trash(video) else {
            return XCTFail("a trashed draft's screen leaves")
        }
        let deleted = await photos.batches
        XCTAssertEqual(deleted, [])
        XCTAssertEqual(store.drafts, [])
        model.path = []
        XCTAssertFalse(folderExists(draft))
    }

    /// A draft that reached the clip list analyzed reopens there, with its clips.
    func testAnAnalyzedDraftReopensOnItsClips() async throws {
        let store = DraftStore(directory: directory)
        let draft = try await makeDraft(in: store)
        let clips = [clip(1), clip(5)]
        store.update(draft.id) { $0.clips = clips }
        let frame = PoseFrameResult(frameIndex: 3, timestamp: 0.1, keypoints: [])
        store.saveAnalysis(DraftAnalysis(poseFrames: [frame]), for: draft.id)
        for _ in 0..<200 {
            if await store.analysis(for: draft.id) != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let model = VideoLibraryViewModel(drafts: store, deleteVideos: { _ in })

        model.reopen(draft)
        try await waitForPath(model)

        let video = try XCTUnwrap(model.path.last)
        XCTAssertEqual(video.draftClips, clips)
        XCTAssertEqual(video.detectedClips?.clips.count, 0)
        XCTAssertEqual(video.detectedClips?.poseFrames.map(\.frameIndex), [3])
    }

    /// One that went to the clip list by "Clip it", with no analysis kept, reopens on Processing,
    /// where the analysis can still run.
    func testADraftNeverAnalyzedReopensOnProcessing() async throws {
        let store = DraftStore(directory: directory)
        let draft = try await makeDraft(in: store)
        store.update(draft.id) { $0.clips = [clip(1)] }
        let model = VideoLibraryViewModel(drafts: store, deleteVideos: { _ in })

        model.reopen(draft)
        try await waitForPath(model)

        let video = try XCTUnwrap(model.path.last)
        XCTAssertNil(video.detectedClips)
        XCTAssertNil(video.draftClips)
        XCTAssertEqual(video.draftID, draft.id)
    }
}

private actor PhotosDeletions {
    private(set) var batches: [[String]] = []

    func record(_ batch: [String]) {
        batches.append(batch)
    }
}
