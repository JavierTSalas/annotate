import XCTest
@testable import AnnotateCore

final class HotkeyGestureTests: XCTestCase {
    typealias A = HotkeyGesture.Action

    func testWheelSegmentsSitWhereTheyAreDrawn() {
        let w = WheelLayout()
        XCTAssertEqual(w.item(at: 0, 60), .pencil)
        XCTAssertEqual(w.item(at: -60, 10), .undo)
        XCTAssertEqual(w.item(at: 60, 10), .redo)
        XCTAssertEqual(w.item(at: 40, -50), .clearAll)
        XCTAssertEqual(w.item(at: -40, -50), .eraser)
        XCTAssertNil(w.item(at: 5, 5), "the center cancels")
        for item in WheelLayout.items {
            let a = WheelLayout.centerAngle(of: item) * .pi / 180
            XCTAssertEqual(w.item(at: cos(a) * 60, sin(a) * 60), item)
        }
    }

    func testTapSwitchesThePenOnAtKeyDownAndOffWithTheNextTap() {
        var g = HotkeyGesture()
        XCTAssertEqual(g.keyDown(at: 0, penOn: false, x: 0, y: 0), [.penOn])
        XCTAssertEqual(g.keyUp(at: 90, x: 0, y: 0), [])
        XCTAssertEqual(g.keyDown(at: 1_000, penOn: true, x: 0, y: 0), [])
        XCTAssertEqual(g.keyUp(at: 1_080, x: 0, y: 0), [.penOff])
        XCTAssertFalse(g.isKeyDown)
    }

    func testAutoRepeatIsIgnored() {
        var g = HotkeyGesture()
        _ = g.keyDown(at: 0, penOn: false, x: 0, y: 0)
        XCTAssertEqual(g.keyDown(at: 30, penOn: true, x: 0, y: 0), [])
    }

    func testHoldOpensTheWheelAt180ms() {
        var g = HotkeyGesture()
        _ = g.keyDown(at: 1_000, penOn: true, x: 300, y: 200)
        XCTAssertEqual(g.nextWakeMs, 1_180)
        XCTAssertEqual(g.tick(at: 1_179), [])
        XCTAssertEqual(g.tick(at: 1_180), [.showWheel(x: 300, y: 200)])
        XCTAssertTrue(g.isWheelOpen)
        XCTAssertNil(g.nextWakeMs)
        XCTAssertEqual(g.pointer(at: 1_200, x: 300, y: 260), [.highlight(.pencil)])
        XCTAssertEqual(g.pointer(at: 1_210, x: 301, y: 262), [], "same segment, no event")
        XCTAssertEqual(g.pointer(at: 1_220, x: 240, y: 205), [.highlight(.undo)])
        XCTAssertEqual(g.keyUp(at: 1_300, x: 240, y: 205), [.hideWheel, .select(.undo)])
    }

    func testReleaseInTheCenterClosesTheWheelAndKeepsThePen() {
        var g = HotkeyGesture()
        _ = g.keyDown(at: 0, penOn: false, x: 0, y: 0)
        _ = g.tick(at: 200)
        XCTAssertEqual(g.keyUp(at: 400, x: 3, y: 3), [.hideWheel, .cancel])
    }

    func testActionItemRestoresThePenThatWasOff() {
        var g = HotkeyGesture()
        XCTAssertEqual(g.keyDown(at: 0, penOn: false, x: 0, y: 0), [.penOn])
        _ = g.tick(at: 180)
        XCTAssertEqual(g.keyUp(at: 400, x: 50, y: -60), [.hideWheel, .select(.clearAll), .penOff])
    }

    func testToolItemKeepsThePenLive() {
        var g = HotkeyGesture()
        _ = g.keyDown(at: 0, penOn: false, x: 0, y: 0)
        _ = g.tick(at: 180)
        XCTAssertEqual(g.keyUp(at: 400, x: -40, y: -50), [.hideWheel, .select(.eraser)])
    }

    func testFlickSelectsBeforeTheWheelDraws() {
        var g = HotkeyGesture()
        _ = g.keyDown(at: 0, penOn: true, x: 100, y: 100)
        XCTAssertEqual(g.pointer(at: 40, x: 110, y: 100), [], "below the flick distance")
        XCTAssertEqual(g.pointer(at: 60, x: 140, y: 108), [.select(.redo)])
        XCTAssertNil(g.nextWakeMs, "the wheel never opens")
        XCTAssertEqual(g.tick(at: 500), [])
        XCTAssertEqual(g.keyUp(at: 520, x: 140, y: 108), [])
    }

    /// Opening the pen and moving to where you write is not a flick: in a recording
    /// a move to the left right after pen-on undid a clear and the marks came back.
    func testMoveAfterAPenOnIsNotAFlick() {
        var g = HotkeyGesture()
        XCTAssertEqual(g.keyDown(at: 0, penOn: false, x: 100, y: 100), [.penOn])
        XCTAssertEqual(g.pointer(at: 60, x: -125, y: 112), [], "a fast move left is not Undo")
        XCTAssertNil(g.nextWakeMs, "the wheel does not open after the move")
        XCTAssertEqual(g.tick(at: 400), [])
        XCTAssertEqual(g.keyUp(at: 450, x: -200, y: 110), [], "the pen stays on, nothing selected")
        XCTAssertFalse(g.isKeyDown)
    }

    func testMoveAfterAPenOnToTheLowerRightDoesNotClear() {
        var g = HotkeyGesture()
        _ = g.keyDown(at: 0, penOn: false, x: 100, y: 100)
        XCTAssertEqual(g.pointer(at: 90, x: 135, y: 50), [])
        XCTAssertEqual(g.keyUp(at: 300, x: 300, y: -100), [])
    }

    func testLateTickIsCaughtByPointer() {
        var g = HotkeyGesture()
        _ = g.keyDown(at: 0, penOn: true, x: 0, y: 0)
        XCTAssertEqual(g.pointer(at: 250, x: 0, y: 70), [.showWheel(x: 0, y: 0), .highlight(.pencil)])
    }

    func testReleaseAfterTheHoldWithoutATickStillSelects() {
        var g = HotkeyGesture()
        _ = g.keyDown(at: 0, penOn: true, x: 0, y: 0)
        XCTAssertEqual(g.keyUp(at: 300, x: 60, y: 10), [.select(.redo)])
    }

    func testEscapeClosesTheWheelAndSwitchesThePenOff() {
        var g = HotkeyGesture()
        _ = g.keyDown(at: 0, penOn: true, x: 0, y: 0)
        _ = g.tick(at: 180)
        XCTAssertEqual(g.escape(), [.hideWheel, .cancel, .penOff])
        XCTAssertEqual(g.keyUp(at: 300, x: 0, y: 0), [])
        XCTAssertEqual(g.escape(), [])
    }
}
