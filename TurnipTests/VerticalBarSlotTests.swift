import SwiftUI
import XCTest
@testable import Turnip

/// Which of the Profile's pushed screens has its top controls drawn down iPhone Duo's vertical bar
/// (`VerticalBarSlot`), as screens appear and disappear in the orders a navigation stack tells
/// them in.
@MainActor
final class VerticalBarSlotTests: XCTestCase {
    private let lower = UUID()
    private let upper = UUID()
    private let controls = AnyView(EmptyView())

    func testNothingShowsBeforeAScreenAppears() {
        let slot = VerticalBarSlot()
        XCTAssertNil(slot.owner)
        XCTAssertNil(slot.controls)
    }

    /// A push that tells the arriving screen first.
    func testAPushedScreenKeepsTheColumnWhenTheOneUnderItDisappearsAfter() {
        let slot = VerticalBarSlot()
        slot.show(controls, for: lower)
        slot.show(controls, for: upper)
        slot.clear(for: lower)
        XCTAssertEqual(slot.owner, upper)
        XCTAssertNotNil(slot.controls)
    }

    /// A push that tells the leaving screen first.
    func testAPushedScreenTakesTheColumnAfterTheOneUnderItDisappears() {
        let slot = VerticalBarSlot()
        slot.show(controls, for: lower)
        slot.clear(for: lower)
        slot.show(controls, for: upper)
        XCTAssertEqual(slot.owner, upper)
    }

    /// A cancelled swipe back: the screen underneath appears, then disappears again, and the top
    /// screen, which never disappeared, is told nothing.
    func testACancelledSwipeBackHandsTheColumnBack() {
        let slot = VerticalBarSlot()
        slot.show(controls, for: upper)
        slot.show(controls, for: lower)
        slot.clear(for: lower)
        XCTAssertEqual(slot.owner, upper)
        XCTAssertNotNil(slot.controls)
    }

    func testTheLastScreenDisappearingEmptiesTheColumn() {
        let slot = VerticalBarSlot()
        slot.show(controls, for: upper)
        slot.clear(for: upper)
        XCTAssertNil(slot.owner)
        XCTAssertNil(slot.controls)
    }

    /// A screen under another changes what it shows: the column keeps the top screen's.
    func testAScreenUnderAnotherCantTakeTheColumnBack() {
        let slot = VerticalBarSlot()
        slot.show(controls, for: lower)
        slot.show(controls, for: upper)
        slot.update(controls, for: lower)
        XCTAssertEqual(slot.owner, upper)
    }

    /// A screen that never appeared, or already disappeared, changes nothing.
    func testAScreenNotUpChangesNothing() {
        let slot = VerticalBarSlot()
        slot.show(controls, for: upper)
        slot.update(controls, for: lower)
        slot.clear(for: lower)
        XCTAssertEqual(slot.owner, upper)
        XCTAssertNotNil(slot.controls)
    }
}
