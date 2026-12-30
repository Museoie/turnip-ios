import AVFoundation
import XCTest
@testable import Turnip

@MainActor
final class SpinachViewModelTests: XCTestCase {
    func testSingleClipTrimOnlyUpdatesSelectedClip() {
        let first = SpinachClip(assetIdentifier: "a", sourceDuration: 4.0)
        let second = SpinachClip(assetIdentifier: "b", sourceDuration: 6.0)
        let viewModel = SpinachViewModel(clips: [first, second])

        viewModel.selectClip(second.id)
        XCTAssertEqual(viewModel.trimStart(to: 1.0), 1.0, accuracy: 1e-6)
        XCTAssertEqual(viewModel.trimEnd(to: 3.5), 3.5, accuracy: 1e-6)
        viewModel.finishTrim()

        XCTAssertEqual(viewModel.clips[0].window, TrickWindow(startTime: 0, endTime: 4.0))
        XCTAssertEqual(viewModel.clips[1].window.startTime, 1.0, accuracy: 1e-6)
        XCTAssertEqual(viewModel.clips[1].window.endTime, 3.5, accuracy: 1e-6)
        XCTAssertEqual(viewModel.totalDuration, 6.5, accuracy: 1e-6)
    }

    func testAllClipsTrimAppliesAbsoluteWindowClampedPerClip() {
        let shortClip = SpinachClip(assetIdentifier: "short", sourceDuration: 2.0)
        let mediumClip = SpinachClip(assetIdentifier: "med", sourceDuration: 3.5)
        let longClip = SpinachClip(assetIdentifier: "long", sourceDuration: 6.0)
        let viewModel = SpinachViewModel(clips: [shortClip, mediumClip, longClip])

        viewModel.setRangeScope(.all)
        XCTAssertEqual(viewModel.trimStart(to: 0.5), 0.5, accuracy: 1e-6)
        XCTAssertEqual(viewModel.trimEnd(to: 3.0), 3.0, accuracy: 1e-6)
        viewModel.finishTrim()

        XCTAssertEqual(viewModel.sharedWindow.startTime, 0.5, accuracy: 1e-6)
        XCTAssertEqual(viewModel.sharedWindow.endTime, 3.0, accuracy: 1e-6)
        XCTAssertTrue(viewModel.sharedWindowClampsShorterClips)

        // Short clip (2.0s) clamps end to 2.0s while keeping start at 0.5s.
        XCTAssertEqual(viewModel.clips[0].window.startTime, 0.5, accuracy: 1e-6)
        XCTAssertEqual(viewModel.clips[0].window.endTime, 2.0, accuracy: 1e-6)
        // Medium and long clips both take [0.5s, 3.0s].
        XCTAssertEqual(viewModel.clips[1].window.startTime, 0.5, accuracy: 1e-6)
        XCTAssertEqual(viewModel.clips[1].window.endTime, 3.0, accuracy: 1e-6)
        XCTAssertEqual(viewModel.clips[2].window.startTime, 0.5, accuracy: 1e-6)
        XCTAssertEqual(viewModel.clips[2].window.endTime, 3.0, accuracy: 1e-6)
    }

    func testReorderAndRemoveClipsKeepSelectionValid() {
        let first = SpinachClip(assetIdentifier: "a", sourceDuration: 3.0)
        let second = SpinachClip(assetIdentifier: "b", sourceDuration: 4.0)
        let third = SpinachClip(assetIdentifier: "c", sourceDuration: 5.0)
        let viewModel = SpinachViewModel(clips: [first, second, third])

        viewModel.selectClip(first.id)
        viewModel.moveSelectedClip(by: 1)
        XCTAssertEqual(viewModel.clips.map(\.assetIdentifier), ["b", "a", "c"])
        XCTAssertEqual(viewModel.selectedClipID, first.id)

        viewModel.removeClip(first.id)
        XCTAssertEqual(viewModel.clips.map(\.assetIdentifier), ["b", "c"])
        XCTAssertEqual(viewModel.selectedClipID, third.id)

        // Cannot remove the final remaining clip.
        viewModel.removeClip(third.id)
        XCTAssertEqual(viewModel.clips.count, 1)
        viewModel.removeClip(second.id)
        XCTAssertEqual(viewModel.clips.count, 1)
    }

    func testResetRangeInAllModeResetsEveryClip() {
        let first = SpinachClip(assetIdentifier: "a", sourceDuration: 3.0)
        let second = SpinachClip(assetIdentifier: "b", sourceDuration: 5.0)
        let viewModel = SpinachViewModel(clips: [first, second])

        viewModel.setRangeScope(.all)
        viewModel.trimStart(to: 1.0)
        viewModel.trimEnd(to: 2.5)
        viewModel.resetRange()

        XCTAssertEqual(viewModel.sharedWindow, TrickWindow(startTime: 0, endTime: 5.0))
        XCTAssertEqual(viewModel.clips[0].window, TrickWindow(startTime: 0, endTime: 3.0))
        XCTAssertEqual(viewModel.clips[1].window, TrickWindow(startTime: 0, endTime: 5.0))
    }

    func testSaveCollageExportsAndSavesWithAlbumAndAudioChoice() async {
        let first = SpinachClip(assetIdentifier: "a", sourceDuration: 2.0)
        let second = SpinachClip(assetIdentifier: "b", sourceDuration: 3.0)
        let dummyAsset = AVURLAsset(url: URL(fileURLWithPath: "/dev/null"))

        var exportedAudioFlag: Bool?
        var savedAlbum: String?
        var exportedCount = 0

        let viewModel = SpinachViewModel(
            clips: [first, second],
            sourceAssets: [first.id: dummyAsset, second.id: dummyAsset],
            exportPatch: { segments, includeAudio, directory, progress in
                exportedCount = segments.count
                exportedAudioFlag = includeAudio
                progress(0.5)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let out = directory.appendingPathComponent("patched.mp4")
                try Data("mp4".utf8).write(to: out)
                progress(1.0)
                return out
            },
            saveVideoToPhotos: { _, album in
                savedAlbum = album
                return "saved-id"
            },
            albumDestination: { "Turnip" }
        )

        viewModel.toggleAudio()
        XCTAssertFalse(viewModel.includeAudio)

        viewModel.saveCollage()
        for _ in 0..<50 where viewModel.isExporting {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(exportedCount, 2)
        XCTAssertEqual(exportedAudioFlag, false)
        XCTAssertEqual(savedAlbum, "Turnip")
        XCTAssertTrue(viewModel.hasSavedExport)
        XCTAssertTrue(viewModel.savedNoticeVisible)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testAppendClipsSelectsFirstAddedAndExpandsUntrimmedSharedWindow() {
        let first = SpinachClip(assetIdentifier: "a", sourceDuration: 3.0)
        let second = SpinachClip(assetIdentifier: "b", sourceDuration: 4.0)
        let viewModel = SpinachViewModel(clips: [first, second])

        let third = SpinachClip(assetIdentifier: "c", sourceDuration: 7.0)
        let fourth = SpinachClip(assetIdentifier: "d", sourceDuration: 2.5)
        viewModel.appendClips([third, fourth])

        XCTAssertEqual(viewModel.clips.map(\.assetIdentifier), ["a", "b", "c", "d"])
        XCTAssertEqual(viewModel.selectedClipID, third.id)
        XCTAssertEqual(viewModel.activePlaybackClipIndex, 2)
        XCTAssertEqual(viewModel.sharedWindow, TrickWindow(startTime: 0, endTime: 7.0))
        XCTAssertEqual(viewModel.clips[2].window, TrickWindow(startTime: 0, endTime: 7.0))
        XCTAssertEqual(viewModel.clips[3].window, TrickWindow(startTime: 0, endTime: 2.5))
    }

    func testAppendClipsInAllScopeAppliesActiveSharedWindow() {
        let first = SpinachClip(assetIdentifier: "a", sourceDuration: 5.0)
        let second = SpinachClip(assetIdentifier: "b", sourceDuration: 6.0)
        let viewModel = SpinachViewModel(clips: [first, second])

        viewModel.setRangeScope(.all)
        viewModel.trimStart(to: 1.0)
        viewModel.trimEnd(to: 3.0)
        viewModel.finishTrim()

        let shortAdded = SpinachClip(assetIdentifier: "short", sourceDuration: 2.0)
        let longAdded = SpinachClip(assetIdentifier: "long", sourceDuration: 8.0)
        viewModel.appendClips([shortAdded, longAdded])

        XCTAssertEqual(viewModel.clips.count, 4)
        XCTAssertEqual(viewModel.selectedClipID, shortAdded.id)
        XCTAssertEqual(viewModel.sharedWindow.startTime, 1.0, accuracy: 1e-6)
        XCTAssertEqual(viewModel.sharedWindow.endTime, 3.0, accuracy: 1e-6)
        XCTAssertEqual(viewModel.clips[2].window.startTime, 1.0, accuracy: 1e-6)
        XCTAssertEqual(viewModel.clips[2].window.endTime, 2.0, accuracy: 1e-6)
        XCTAssertEqual(viewModel.clips[3].window.startTime, 1.0, accuracy: 1e-6)
        XCTAssertEqual(viewModel.clips[3].window.endTime, 3.0, accuracy: 1e-6)
    }

    func testAddClipsResolvesAppendsAndIncludesNewClipsInExport() async {
        let first = SpinachClip(assetIdentifier: "a", sourceDuration: 2.0)
        let dummyAsset = AVURLAsset(url: URL(fileURLWithPath: "/dev/null"))
        let addedID = UUID()
        let addedSource = SpinachSourceClip(
            id: addedID,
            assetIdentifier: "b",
            asset: dummyAsset,
            sourceDuration: 4.0,
            displaySize: CGSize(width: 1080, height: 1920),
            hasAudio: true
        )
        var exportedCount = 0

        let viewModel = SpinachViewModel(
            clips: [first],
            sourceAssets: [first.id: dummyAsset],
            exportPatch: { segments, _, directory, _ in
                exportedCount = segments.count
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let out = directory.appendingPathComponent("patched.mp4")
                try Data("mp4".utf8).write(to: out)
                return out
            }
        )

        viewModel.addClips(identifiers: ["b"]) { _, onProgress in
            onProgress(SpinachResolutionProgress(currentIndex: 0, totalCount: 1, phase: .exporting))
            return [addedSource]
        }
        for _ in 0..<50 where viewModel.isAddingClips {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(viewModel.clips.map(\.id), [first.id, addedID])
        XCTAssertEqual(viewModel.selectedClipID, addedID)
        XCTAssertNil(viewModel.addClipsErrorMessage)

        viewModel.saveCollage()
        for _ in 0..<50 where viewModel.isExporting {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(exportedCount, 2)
    }
}
