import AVFoundation
import Photos
import XCTest
@testable import Turnip

/// Processing's trash (`VideoLibraryViewModel.trash`) against an injected deleter, so no Photos
/// library or prompt is reached. The video is in no loaded grid, so it has no neighbor to slide to.
@MainActor
final class VideoLibraryTrashTests: XCTestCase {
    private let video = SelectedVideo(
        assetIdentifier: "asset-1", asset: AVURLAsset(url: URL(filePath: "/tmp/turnip-trash.mov")), duration: 4)

    func testDeletingTheVideoAsksPhotosForItAlone() async {
        let deleted = DeletedIdentifiers()
        let model = VideoLibraryViewModel(deleteVideos: { await deleted.append($0) })

        _ = await model.trash(video)

        let identifiers = await deleted.identifiers
        XCTAssertEqual(identifiers, [["asset-1"]])
    }

    func testAVideoWithNoNeighborClosesTheScreenOnceDeleted() async {
        let model = VideoLibraryViewModel(deleteVideos: { _ in })

        guard case .close = await model.trash(video) else {
            return XCTFail("with no video beside it, the screen leaves")
        }
    }

    /// Declining Photos' own confirmation is the user changing their mind: nothing to report.
    func testDecliningPhotosConfirmationKeepsTheVideo() async {
        let model = VideoLibraryViewModel(deleteVideos: { _ in throw PHPhotosError(.userCancelled) })

        guard case .kept = await model.trash(video) else {
            return XCTFail("a declined delete keeps the video and the screen")
        }
    }

    func testAFailedDeleteSaysWhy() async {
        struct Refused: LocalizedError {
            var errorDescription: String? { "The library refused." }
        }
        let model = VideoLibraryViewModel(deleteVideos: { _ in throw Refused() })

        guard case .failed(let message) = await model.trash(video) else {
            return XCTFail("a failed delete reports its reason")
        }
        XCTAssertEqual(message, "The library refused.")
    }
}

private actor DeletedIdentifiers {
    private(set) var identifiers: [[String]] = []

    func append(_ batch: [String]) {
        identifiers.append(batch)
    }
}
