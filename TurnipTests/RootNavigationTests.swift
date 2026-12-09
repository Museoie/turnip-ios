import SwiftUI
import XCTest
@testable import Turnip

/// The root screen's layout decisions, each a pure function of one input: the page the app opens
/// on, whether the safe area holds iPhone Duo's vertical bar and on which side, and how many
/// columns the gallery lays out across a width.
@MainActor
final class RootNavigationTests: XCTestCase {
    // MARK: - Landing page

    /// An in-memory library: nothing read from or written to disk.
    private func makeLibrary() -> ClipLibrary {
        ClipLibrary(fileURL: nil, vocabulary: { .seed }, announce: { _ in })
    }

    func testOpensOnTheGalleryBeforeAnyClipIsSaved() {
        XCTAssertEqual(MainTab.landing(for: makeLibrary()), .home)
    }

    func testOpensOnTheProfileOnceAClipIsSaved() {
        let library = makeLibrary()
        let clip = LibrarySave.Clip(
            id: UUID(), window: TrickWindow(startTime: 4, endTime: 5.5), exportAssetID: "export-1",
            names: [], isMe: true, isAutoDetected: true, proposal: nil)
        library.record(
            LibrarySave(sourceAssetID: "source-1", sourceDuration: 30, clips: [clip]), sourceRecordedAt: Date())
        XCTAssertEqual(MainTab.landing(for: library), .profile)
    }

    // MARK: - Vertical bar

    func testNoSideInsetsIsNoVerticalBar() {
        XCTAssertNil(VerticalBar(safeAreaInsets: EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)))
    }

    func testEqualSideInsetsAreAMarginNotAVerticalBar() {
        XCTAssertNil(VerticalBar(safeAreaInsets: EdgeInsets(top: 0, leading: 59, bottom: 21, trailing: 59)))
    }

    func testANarrowOneSidedInsetIsNotAVerticalBar() {
        XCTAssertNil(VerticalBar(safeAreaInsets: EdgeInsets(top: 20, leading: 0, bottom: 20, trailing: 20)))
    }

    /// `VerticalBar.minimumWidth` is the line: an inset that much wider than the other side's is a bar,
    /// and one a point narrower isn't — on either side.
    func testAnInsetExactlyTheMinimumWidthWiderIsAVerticalBar() {
        let trailing = VerticalBar(safeAreaInsets: EdgeInsets(top: 20, leading: 0, bottom: 20, trailing: 44))
        XCTAssertEqual(trailing, VerticalBar(edge: .trailing, width: 44))
        XCTAssertNil(VerticalBar(safeAreaInsets: EdgeInsets(top: 20, leading: 0, bottom: 20, trailing: 43)))

        let leading = VerticalBar(safeAreaInsets: EdgeInsets(top: 20, leading: 44, bottom: 20, trailing: 0))
        XCTAssertEqual(leading, VerticalBar(edge: .leading, width: 44))
        XCTAssertNil(VerticalBar(safeAreaInsets: EdgeInsets(top: 20, leading: 43, bottom: 20, trailing: 0)))
    }

    func testAWideTrailingInsetIsATrailingVerticalBar() {
        let bar = VerticalBar(safeAreaInsets: EdgeInsets(top: 20, leading: 0, bottom: 20, trailing: 84))
        XCTAssertEqual(bar, VerticalBar(edge: .trailing, width: 84))
    }

    func testAWideLeadingInsetIsALeadingVerticalBar() {
        let bar = VerticalBar(safeAreaInsets: EdgeInsets(top: 20, leading: 84, bottom: 20, trailing: 0))
        XCTAssertEqual(bar, VerticalBar(edge: .leading, width: 84))
    }

    /// The bar is the whole inset on its side, not its difference from the other side's.
    func testTheBarIsAsWideAsItsWholeInset() {
        let bar = VerticalBar(safeAreaInsets: EdgeInsets(top: 20, leading: 20, bottom: 20, trailing: 84))
        XCTAssertEqual(bar, VerticalBar(edge: .trailing, width: 84))
    }

    // MARK: - Where the column's controls start

    /// The outer display's column, as measured in the iOS 27.2 simulator.
    private let column = CGSize(width: 84, height: 678)

    /// Nothing reserved over the column, as before iOS 27.1: the spacing alone.
    func testNoOcclusionLeavesOnlyTheSpacing() {
        XCTAssertEqual(VerticalBar.controlsTop(below: [], columnSize: column), VerticalBar.statusBarSpacing)
    }

    /// The outer display: the status UI's 174 pt region down the column, with the camera cutout
    /// inside it, both measured in the iOS 27.2 simulator.
    func testTheControlsStartUnderTheStatusRegion() {
        let status = CGRect(x: 0, y: 0, width: 84, height: 174)
        let cutout = CGRect(x: 17.67, y: 29.33, width: 37, height: 37)
        XCTAssertEqual(
            VerticalBar.controlsTop(below: [cutout, status], columnSize: column),
            174 + VerticalBar.statusBarSpacing)
    }

    /// The status UI grows while it shows more, such as Maps' directions, and the controls follow.
    func testAGrownStatusRegionMovesTheControlsDown() {
        let grown = CGRect(x: 0, y: 0, width: 84, height: 260)
        XCTAssertEqual(
            VerticalBar.controlsTop(below: [grown], columnSize: column), 260 + VerticalBar.statusBarSpacing)
    }

    /// A region starting within the spacing under the status UI joins it; one further down leaves
    /// the controls room above it.
    func testOnlyRegionsChainedDownFromTheTopCount() {
        let status = CGRect(x: 0, y: 0, width: 84, height: 124)
        let touching = CGRect(x: 0, y: 130, width: 84, height: 20)
        XCTAssertEqual(
            VerticalBar.controlsTop(below: [status, touching], columnSize: column),
            150 + VerticalBar.statusBarSpacing)
        let apart = CGRect(x: 0, y: 400, width: 84, height: 20)
        XCTAssertEqual(
            VerticalBar.controlsTop(below: [status, apart], columnSize: column),
            124 + VerticalBar.statusBarSpacing)
    }

    /// A region covering the column is no head of it: the controls stop half the column down,
    /// on screen.
    func testARegionCoveringTheColumnIsBoundedToHalfOfIt() {
        let whole = CGRect(x: 0, y: 0, width: 84, height: 678)
        XCTAssertEqual(VerticalBar.controlsTop(below: [whole], columnSize: column), 339)
    }

    /// The inner display's inactive camera cutout sits over the pages, beside the column.
    func testARegionBesideTheColumnIsIgnored() {
        let beside = CGRect(x: -190, y: 0, width: 58, height: 60)
        XCTAssertEqual(VerticalBar.controlsTop(below: [beside], columnSize: column), VerticalBar.statusBarSpacing)
    }

    // MARK: - The status UI's corner block

    /// iPhone Duo's inner display held upright, as measured in the iOS 27.2 simulator.
    func testABlockInTheTopTrailingCornerIsTheStatusCorner() {
        let block = CGRect(x: 525, y: 0, width: 144, height: 82)
        let corner = StatusCorner(
            occlusions: [block], windowSize: CGSize(width: 669, height: 951), safeAreaTop: 82)
        XCTAssertEqual(corner?.width, 144)
    }

    /// Every other iPhone's status bar: a strip spanning the window, above the safe area. An
    /// iPhone 18 Pro, as measured in the iOS 27.2 simulator.
    func testAStatusBarStripIsNoCorner() {
        let strip = CGRect(x: 0, y: 0, width: 402, height: 54)
        XCTAssertNil(StatusCorner(
            occlusions: [strip], windowSize: CGSize(width: 402, height: 874), safeAreaTop: 62))
    }

    /// An iPhone without a sensor housing: the strip reaches the safe area, but spans the window.
    func testAStripReachingTheSafeAreaIsStillNoCorner() {
        let strip = CGRect(x: 0, y: 0, width: 375, height: 20)
        XCTAssertNil(StatusCorner(
            occlusions: [strip], windowSize: CGSize(width: 375, height: 667), safeAreaTop: 20))
    }

    /// A block too wide to leave the row room beside it is no corner: the bar keeps its items.
    func testABlockWiderThanHalfTheWindowIsNoCorner() {
        let block = CGRect(x: 300, y: 0, width: 369, height: 82)
        XCTAssertNil(StatusCorner(
            occlusions: [block], windowSize: CGSize(width: 669, height: 951), safeAreaTop: 82))
    }

    /// A camera cutout in the middle of the top edge leaves the bar's trailing items alone.
    func testARegionAwayFromTheTrailingEdgeIsNoCorner() {
        let cutout = CGRect(x: 300, y: 0, width: 69, height: 82)
        XCTAssertNil(StatusCorner(
            occlusions: [cutout], windowSize: CGSize(width: 669, height: 951), safeAreaTop: 82))
    }

    /// A region in the corner that stops short of the safe area leaves the bar's items clear of it.
    func testABlockAboveTheSafeAreaIsNoCorner() {
        let block = CGRect(x: 525, y: 0, width: 144, height: 40)
        XCTAssertNil(StatusCorner(
            occlusions: [block], windowSize: CGSize(width: 669, height: 951), safeAreaTop: 82))
    }

    /// A region at the trailing edge that starts below the top isn't the status UI's block.
    func testABlockBelowTheTopEdgeIsNoCorner() {
        let block = CGRect(x: 525, y: 20, width: 144, height: 82)
        XCTAssertNil(StatusCorner(
            occlusions: [block], windowSize: CGSize(width: 669, height: 951), safeAreaTop: 82))
    }

    /// A region wholly past the trailing edge covers nothing in the window.
    func testABlockPastTheTrailingEdgeIsNoCorner() {
        let block = CGRect(x: 669, y: 0, width: 144, height: 82)
        XCTAssertNil(StatusCorner(
            occlusions: [block], windowSize: CGSize(width: 669, height: 951), safeAreaTop: 82))
    }

    /// A grown block keeps reaching the safe area, and the controls move further in with it.
    func testAWiderBlockMovesTheControlsIn() {
        let block = CGRect(x: 469, y: 0, width: 200, height: 82)
        let corner = StatusCorner(
            occlusions: [block], windowSize: CGSize(width: 669, height: 951), safeAreaTop: 82)
        XCTAssertEqual(corner?.width, 200)
    }

    // MARK: - Gallery columns

    func testEveryIPhoneHeldUprightKeepsThreeColumns() {
        for width: CGFloat in [320, 375, 393, 402, 430, 440] {
            XCTAssertEqual(GalleryGrid.columnCount(forWidth: width), 3, "at \(width) pt")
        }
    }

    /// Beside iPhone Duo's vertical bar the outer display's grid is narrower than any other
    /// iPhone's, and still three columns.
    func testANarrowGridKeepsThreeColumns() {
        XCTAssertEqual(GalleryGrid.columnCount(forWidth: 374), 3)
        XCTAssertEqual(GalleryGrid.columnCount(forWidth: 0), 3)
    }

    func testWiderGridsGainColumnsUpToSix() {
        XCTAssertEqual(GalleryGrid.columnCount(forWidth: 517), 3)
        XCTAssertEqual(GalleryGrid.columnCount(forWidth: 518), 4)
        XCTAssertEqual(GalleryGrid.columnCount(forWidth: 647), 4)
        XCTAssertEqual(GalleryGrid.columnCount(forWidth: 648), 5)
        XCTAssertEqual(GalleryGrid.columnCount(forWidth: 777), 5)
        XCTAssertEqual(GalleryGrid.columnCount(forWidth: 778), 6)
    }

    func testAVeryWideGridStopsAtSixColumns() {
        XCTAssertEqual(GalleryGrid.columnCount(forWidth: 1_366), 6)
    }
}
