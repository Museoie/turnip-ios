import XCTest
@testable import Turnip

@MainActor
final class VideoLibrarySpinachSelectionTests: XCTestCase {
    func testToggleGalleryModeAndMultiSelectionOrder() {
        let viewModel = VideoLibraryViewModel(authorization: .authorized)
        XCTAssertEqual(viewModel.galleryMode, .turnip)
        XCTAssertFalse(viewModel.hasSpinachSelection)

        // Selection is ignored in Turnip mode.
        viewModel.toggleSpinachSelection("clip-1")
        XCTAssertTrue(viewModel.selectedSpinachIdentifiers.isEmpty)

        viewModel.toggleGalleryMode()
        XCTAssertEqual(viewModel.galleryMode, .spinach)

        viewModel.toggleSpinachSelection("clip-1")
        XCTAssertEqual(viewModel.selectedSpinachIdentifiers, ["clip-1"])
        XCTAssertEqual(viewModel.spinachSelectionOrder(for: "clip-1"), 1)
        XCTAssertTrue(viewModel.hasSpinachSelection)
        XCTAssertFalse(viewModel.canStartSpinachPatch)

        viewModel.toggleSpinachSelection("clip-2")
        viewModel.toggleSpinachSelection("clip-3")
        XCTAssertEqual(viewModel.selectedSpinachIdentifiers, ["clip-1", "clip-2", "clip-3"])
        XCTAssertEqual(viewModel.spinachSelectionOrder(for: "clip-2"), 2)
        XCTAssertEqual(viewModel.spinachSelectionOrder(for: "clip-3"), 3)
        XCTAssertTrue(viewModel.canStartSpinachPatch)

        // Deselecting an earlier item preserves order and shifts later badges down.
        viewModel.toggleSpinachSelection("clip-2")
        XCTAssertEqual(viewModel.selectedSpinachIdentifiers, ["clip-1", "clip-3"])
        XCTAssertNil(viewModel.spinachSelectionOrder(for: "clip-2"))
        XCTAssertEqual(viewModel.spinachSelectionOrder(for: "clip-3"), 2)

        // Switching back to Turnip clears selection.
        viewModel.toggleGalleryMode()
        XCTAssertEqual(viewModel.galleryMode, .turnip)
        XCTAssertTrue(viewModel.selectedSpinachIdentifiers.isEmpty)
        XCTAssertFalse(viewModel.hasSpinachSelection)
    }

    func testVideoTileAccessibilityLabelIncludesSelectionOrder() {
        let label = VideoTileView.accessibilityLabel(
            spokenDuration: "8 seconds",
            creationDate: nil,
            isResolving: false,
            selectionOrder: 2
        )
        XCTAssertEqual(label, "Video, 8 seconds, selected 2")
    }
}
