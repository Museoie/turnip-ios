import AVFoundation
import Photos
import XCTest
@testable import Turnip

/// Processing's trash (`VideoLibraryViewModel.trash`) against an injected deleter, so no Photos
/// library or prompt is reached. The video is in no loaded grid, so it has no neighbor to slide to,
/// except where a test loads one of stand-in assets.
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

    /// The next video in the grid takes the deleted one's place, as a swipe toward it would bring it.
    func testTheNextVideoSlidesIntoTheDeletedOnesPlace() async {
        let model = gridModel(["asset-0", "asset-1", "asset-2"])

        guard case .slide(.next, let browse) = await model.trash(video) else {
            return XCTFail("a video with one after it slides the next in")
        }
        XCTAssertTrue(browse())
        XCTAssertEqual(model.resolution?.assetIdentifier, "asset-2")
        model.cancelSelection()
    }

    /// At the grid's end, the one before it comes in from the other side.
    func testThePreviousVideoSlidesInAtTheGridsEnd() async {
        let model = gridModel(["asset-0", "asset-1"])

        guard case .slide(.previous, let browse) = await model.trash(video) else {
            return XCTFail("the last video in the grid slides the previous in")
        }
        XCTAssertTrue(browse())
        XCTAssertEqual(model.resolution?.assetIdentifier, "asset-0")
        model.cancelSelection()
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

/// A model whose grid holds `identifiers` in order, resolving into a manager that never answers.
@MainActor
private func gridModel(_ identifiers: [String]) -> VideoLibraryViewModel {
    let model = VideoLibraryViewModel(
        resolver: PhotoVideoResolver(imageManager: SilentImageManager()), deleteVideos: { _ in })
    model.replaceVideos(with: identifiers.map(GridAsset.init))
    return model
}

/// A `PHAsset` carrying only its identifier, which is all the trash's neighbor lookup reads.
private final class GridAsset: PHAsset, @unchecked Sendable {
    private let identifier: String

    init(_ identifier: String) {
        self.identifier = identifier
        super.init()
    }

    override var localIdentifier: String { identifier }
}

/// Takes a request and never answers it, so a browse stays resolving for the test to read.
private final class SilentImageManager: PHImageManager, @unchecked Sendable {
    override func requestAVAsset(
        forVideo asset: PHAsset,
        options: PHVideoRequestOptions?,
        resultHandler: @escaping (AVAsset?, AVAudioMix?, [AnyHashable: Any]?) -> Void
    ) -> PHImageRequestID {
        1
    }

    override func cancelImageRequest(_ requestID: PHImageRequestID) {}
}

private actor DeletedIdentifiers {
    private(set) var identifiers: [[String]] = []

    func append(_ batch: [String]) {
        identifiers.append(batch)
    }
}
