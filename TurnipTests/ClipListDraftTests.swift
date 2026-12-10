import AVFoundation
import XCTest
@testable import Turnip

/// What Save Clips does with a draft's take (`ClipListDraft`): the Original tile's Keep/Discard,
/// what each saves to Photos and names as the clips' source, and the draft written as it goes.
final class ClipListDraftTests: XCTestCase {
    private var directory: URL!
    private let fullFrame = NormalizedRect(minX: 0, maxX: 1, minY: 0, maxY: 1)

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("turnip-cliplist-drafts-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    /// Everything Photos was asked to save, in order: `original:<file>` or `clip:<file>`.
    private actor PhotosRecorder {
        var saves: [String] = []
        var originalDates: [Date] = []
        /// Every file a take's save was handed, failed saves included, with what it held then.
        var handedTakes: [(url: URL, contents: Data?)] = []
        func handTake(_ url: URL) { handedTakes.append((url, try? Data(contentsOf: url))) }
        func original(_ url: URL, _ date: Date) {
            saves.append("original:\(url.lastPathComponent)")
            originalDates.append(date)
        }
        func clip(_ url: URL) { saves.append("clip:\(url.lastPathComponent)") }
    }

    @MainActor
    private func makeDraft() async throws -> (DraftStore, Draft) {
        let store = DraftStore(directory: directory)
        let take = FileManager.default.temporaryDirectory.appendingPathComponent("take-\(UUID().uuidString).mov")
        try Data("take".utf8).write(to: take)
        return (store, try await store.create(movingTakeAt: take))
    }

    private func clip(_ start: Double, _ end: Double) -> ClipListItem {
        ClipListItem(window: TrickWindow(startTime: start, endTime: end), cropRect: fullFrame)
    }

    @MainActor
    private func makeViewModel(
        store: DraftStore,
        draft: Draft,
        items: [ClipListItem],
        recorder: PhotosRecorder,
        failingClipStart: Double? = nil,
        originalFails: Bool = false,
        scratchDirectory: URL? = nil,
        recordSaved: @escaping RecordSavedClips = { _ in [] }
    ) -> ClipListViewModel {
        ClipListViewModel(
            items: items,
            asset: AVURLAsset(url: URL(fileURLWithPath: "/dev/null")),
            assetIdentifier: draft.assetIdentifier,
            duration: 30,
            draft: ClipListDraft(store: store, draft: draft, analysis: nil),
            exportClip: { spec, _, directory, _ in
                if spec.window.startTime == failingClipStart {
                    throw ClipSaveError.exportFailed(reason: "boom")
                }
                return directory.appendingPathComponent("clip-\(Int(spec.window.startTime)).mp4")
            },
            saveToPhotos: { url, _ in
                await recorder.clip(url)
                return "photos-\(url.deletingPathExtension().lastPathComponent)"
            },
            saveOriginal: { url, date in
                await recorder.handTake(url)
                if originalFails { throw ClipSaveError.photosSaveFailed(reason: "denied") }
                await recorder.original(url, date)
                return "photos-original"
            },
            recordSaved: recordSaved,
            storePose: { _, _ in nil },
            makeDirectory: {
                scratchDirectory ?? FileManager.default.temporaryDirectory
                    .appendingPathComponent("turnip-test-\(UUID().uuidString)", isDirectory: true)
            },
            settingsProvider: { TurnipSettings() },
            announce: { _ in },
            announceAfterScreenChange: { _ in })
    }

    // MARK: - Discard

    @MainActor
    func testDiscardSavesTheClipsAloneUnderTheDraftsOwnSource() async throws {
        let (store, draft) = try await makeDraft()
        let recorder = PhotosRecorder()
        var saves: [LibrarySave] = []
        let viewModel = makeViewModel(
            store: store, draft: draft, items: [clip(2, 5)], recorder: recorder,
            recordSaved: { saves.append($0); return [] })
        XCTAssertTrue(viewModel.isDraft)
        XCTAssertFalse(viewModel.keepsOriginal, "Discard is the default")

        let saved = await viewModel.save()

        XCTAssertTrue(saved)
        let photos = await recorder.saves
        XCTAssertEqual(photos, ["clip:clip-2.mp4"])
        XCTAssertEqual(saves.last?.sourceAssetID, draft.assetIdentifier)
        XCTAssertEqual(saves.last?.sourceRecordedAt, draft.recordedAt)
        XCTAssertNil(store.draft(draft.id), "A saved draft is done with")
        XCTAssertEqual(store.drafts, [])
    }

    // MARK: - Keep

    @MainActor
    func testKeepSavesTheTakeFirstDatedWhenItWasRecordedAndNamesItTheSource() async throws {
        let (store, draft) = try await makeDraft()
        let recorder = PhotosRecorder()
        var saves: [LibrarySave] = []
        let viewModel = makeViewModel(
            store: store, draft: draft, items: [clip(2, 5), clip(8, 10)], recorder: recorder,
            recordSaved: { saves.append($0); return [] })

        viewModel.toggleKeepsOriginal()
        XCTAssertTrue(viewModel.keepsOriginal)
        XCTAssertEqual(store.draft(draft.id)?.keepsOriginal, true, "The choice is written at once")
        let saved = await viewModel.save()

        XCTAssertTrue(saved)
        let photos = await recorder.saves
        XCTAssertEqual(photos, ["original:take.mov", "clip:clip-2.mp4", "clip:clip-8.mp4"])
        let dates = await recorder.originalDates
        XCTAssertEqual(dates, [draft.recordedAt])
        XCTAssertEqual(viewModel.originalAssetID, "photos-original")
        XCTAssertEqual(saves.last?.sourceAssetID, "photos-original")
        XCTAssertNil(store.draft(draft.id))
    }

    /// A kept take with no clip is saved on its own, and that finishes the draft.
    @MainActor
    func testKeepWithNoClipSavesTheTakeAlone() async throws {
        let (store, draft) = try await makeDraft()
        let recorder = PhotosRecorder()
        let viewModel = makeViewModel(store: store, draft: draft, items: [], recorder: recorder)

        viewModel.toggleKeepsOriginal()
        let saved = await viewModel.save()

        XCTAssertTrue(saved)
        let photos = await recorder.saves
        XCTAssertEqual(photos, ["original:take.mov"])
        XCTAssertNil(store.draft(draft.id))
    }

    /// Photos is handed a copy of the take in the run's scratch directory, never the draft's own
    /// file in Application Support, and the copy goes with the run.
    @MainActor
    func testKeepHandsPhotosACopyOfTheTakeFromTheRunsScratchDirectory() async throws {
        let (store, draft) = try await makeDraft()
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("turnip-test-\(UUID().uuidString)", isDirectory: true)
        let recorder = PhotosRecorder()
        let viewModel = makeViewModel(
            store: store, draft: draft, items: [clip(2, 5)], recorder: recorder, scratchDirectory: scratch)

        viewModel.toggleKeepsOriginal()
        let saved = await viewModel.save()

        XCTAssertTrue(saved)
        let handed = await recorder.handedTakes
        XCTAssertEqual(handed.count, 1)
        let take = try XCTUnwrap(handed.first)
        XCTAssertEqual(take.url.deletingLastPathComponent().path, scratch.path)
        XCTAssertEqual(take.url.lastPathComponent, "take.mov", "Photos keeps the take's own name")
        XCTAssertEqual(take.contents, Data("take".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.path), "The copy goes with the run")
    }

    /// A take no longer on disk fails as `ClipPhotosSaver` reports one, without asking Photos.
    @MainActor
    func testAMissingTakeFailsWithoutAskingPhotos() async throws {
        let (store, draft) = try await makeDraft()
        let take = try XCTUnwrap(store.videoURL(for: draft.id))
        try FileManager.default.removeItem(at: take)
        let recorder = PhotosRecorder()
        let viewModel = makeViewModel(store: store, draft: draft, items: [clip(2, 5)], recorder: recorder)

        viewModel.toggleKeepsOriginal()
        let saved = await viewModel.save()

        XCTAssertFalse(saved)
        let handed = await recorder.handedTakes
        XCTAssertEqual(handed.count, 0)
        let photos = await recorder.saves
        XCTAssertEqual(photos, [])
        let message = try XCTUnwrap(viewModel.saveFailureMessage)
        let missing = try XCTUnwrap(ClipPhotosSaveError.missingInputFile(take).errorDescription)
        XCTAssertTrue(message.contains(missing), message)
    }

    /// The take that failed to save leaves every clip unsaved, so a retry starts from it again, and
    /// the choice stays open. The draft keeps its own file; only the copy Photos was handed goes.
    @MainActor
    func testAFailedTakeSaveSavesNothingElseAndKeepsTheDraft() async throws {
        let (store, draft) = try await makeDraft()
        let recorder = PhotosRecorder()
        let viewModel = makeViewModel(
            store: store, draft: draft, items: [clip(2, 5)], recorder: recorder, originalFails: true)

        viewModel.toggleKeepsOriginal()
        let saved = await viewModel.save()

        XCTAssertFalse(saved)
        let photos = await recorder.saves
        XCTAssertEqual(photos, [])
        let take = try XCTUnwrap(store.videoURL(for: draft.id))
        XCTAssertEqual(try Data(contentsOf: take), Data("take".utf8), "The draft keeps its take")
        let handed = await recorder.handedTakes
        XCTAssertEqual(handed.map { FileManager.default.fileExists(atPath: $0.url.path) }, [false])
        let message = try XCTUnwrap(viewModel.saveFailureMessage)
        XCTAssertTrue(message.hasPrefix(ClipListAccessibility.originalSaveFailure(reason: "")), message)
        XCTAssertTrue(message.contains("denied"), message)
        XCTAssertTrue(viewModel.canChangeKeepsOriginal)
        XCTAssertEqual(store.drafts.map(\.id), [draft.id])
    }

    // MARK: - A save cut short

    /// Once a clip is in Photos it names its source in the library, so Keep/Discard holds from
    /// then on, and the draft records what landed for a retry, even one after a kill.
    @MainActor
    func testAPartialSaveHoldsTheChoiceAndRecordsWhatLanded() async throws {
        let (store, draft) = try await makeDraft()
        let recorder = PhotosRecorder()
        let first = clip(2, 5)
        let viewModel = makeViewModel(
            store: store, draft: draft, items: [first, clip(8, 10)], recorder: recorder, failingClipStart: 8)

        let saved = await viewModel.save()

        XCTAssertFalse(saved)
        XCTAssertFalse(viewModel.canChangeKeepsOriginal)
        viewModel.toggleKeepsOriginal()
        XCTAssertFalse(viewModel.keepsOriginal)
        let stored = try XCTUnwrap(store.draft(draft.id))
        XCTAssertFalse(stored.isFinished)
        XCTAssertEqual(stored.sourceAssetID, draft.assetIdentifier)
        XCTAssertEqual(stored.exportAssetIDs[first.id], "photos-clip-2")
        XCTAssertEqual(stored.clips?.map(\.isSaved), [true, false])
    }

    /// A reopened draft picks up where the save left off: the clip already in Photos isn't written
    /// again, and the library keeps the source the first save named.
    @MainActor
    func testAReopenedDraftSavesOnlyWhatIsLeft() async throws {
        let (store, draft) = try await makeDraft()
        let first = clip(2, 5)
        let firstRun = makeViewModel(
            store: store, draft: draft, items: [first, clip(8, 10)], recorder: PhotosRecorder(), failingClipStart: 8)
        _ = await firstRun.save()
        let left = try XCTUnwrap(store.draft(draft.id))

        let recorder = PhotosRecorder()
        var saves: [LibrarySave] = []
        let reopened = makeViewModel(
            store: store, draft: left, items: try XCTUnwrap(left.clips), recorder: recorder,
            recordSaved: { saves.append($0); return [] })
        let saved = await reopened.save()

        XCTAssertTrue(saved)
        let photos = await recorder.saves
        XCTAssertEqual(photos, ["clip:clip-8.mp4"])
        XCTAssertEqual(saves.last?.sourceAssetID, draft.assetIdentifier)
        XCTAssertEqual(saves.last?.clips.count, 2)
    }

    // MARK: - Writing the draft

    @MainActor
    func testTheDraftFollowsTheClipsAsTheyChange() async throws {
        let (store, draft) = try await makeDraft()
        let first = clip(2, 5)
        let viewModel = makeViewModel(
            store: store, draft: draft, items: [first, clip(8, 10)], recorder: PhotosRecorder())
        XCTAssertEqual(store.draft(draft.id)?.clips?.map(\.window.startTime), [2, 8])

        viewModel.applyEditorResult(
            ClipEditorResult(window: TrickWindow(startTime: 1, endTime: 4), cropRect: fullFrame), to: first.id)
        XCTAssertEqual(store.draft(draft.id)?.clips?.map(\.window.startTime), [1, 8])

        viewModel.delete(first.id)
        XCTAssertEqual(store.draft(draft.id)?.clips?.map(\.window.startTime), [8])
    }

    /// A list over a video already in Photos has no Original tile and nothing to keep.
    @MainActor
    func testAVideoInPhotosIsNoDraft() {
        let viewModel = ClipListViewModel(
            items: [clip(2, 5)], asset: AVURLAsset(url: URL(fileURLWithPath: "/dev/null")),
            assetIdentifier: "asset-1", duration: 30, settingsProvider: { TurnipSettings() })

        XCTAssertFalse(viewModel.isDraft)
        XCTAssertFalse(viewModel.canChangeKeepsOriginal)
        viewModel.toggleKeepsOriginal()
        XCTAssertFalse(viewModel.keepsOriginal)
    }
}
