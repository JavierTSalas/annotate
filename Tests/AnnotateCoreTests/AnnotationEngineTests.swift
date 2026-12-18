import XCTest
@testable import AnnotateCore

final class AnnotationEngineTests: XCTestCase {
    typealias Effect = AnnotationEngine.Effect

    private func points(_ y: Double = 0.5) -> [InkPoint] { [InkPoint(x: 0.2, y: y), InkPoint(x: 0.4, y: y, t: 80)] }

    /// Draws one stroke from `start` to `start + 100`.
    @discardableResult
    private func draw(_ e: inout AnnotationEngine, at start: Int64, y: Double = 0.5) -> [Effect] {
        e.strokeBegan(at: start) + e.strokeEnded(points: points(y), at: start + 100)
    }

    private func moments(_ effects: [Effect]) -> [MomentDraft] {
        effects.compactMap { if case .momentClosed(let d) = $0 { return d } else { return nil } }
    }

    private func armed(expiryMs: Int64 = 60_000) -> AnnotationEngine {
        var e = AnnotationEngine(config: .init(expiryMs: expiryMs))
        _ = e.setPen(armed: true, at: 0)
        return e
    }

    // MARK: Pen

    func testStrokesAreIgnoredWhenPenIsOff() {
        var e = AnnotationEngine()
        XCTAssertEqual(draw(&e, at: 0), [])
        XCTAssertTrue(e.document.isEmpty)
    }

    func testPenToggleReportsOnce() {
        var e = AnnotationEngine()
        XCTAssertEqual(e.setPen(armed: true, at: 0), [.penChanged(true)])
        XCTAssertEqual(e.setPen(armed: true, at: 10), [])
        XCTAssertEqual(e.setPen(armed: false, at: 20), [.penChanged(false)])
    }

    // MARK: Moments

    func testEachPenUpAsksForAFrame() {
        var e = armed()
        XCTAssertEqual(draw(&e, at: 1_000), [.inkChanged, .captureFrame(token: 1)])
        XCTAssertEqual(draw(&e, at: 1_500), [.inkChanged, .captureFrame(token: 2)])
    }

    func testTwentyQuickStrokesMakeOneMomentWithTheLastFrame() {
        var e = armed()
        var t: Int64 = 1_000
        for i in 0..<20 {
            XCTAssertEqual(moments(e.tick(at: t)), [])
            draw(&e, at: t, y: 0.1 + Double(i) * 0.01)
            t += 400
        }
        let lastPenUp = t - 400 + 100
        XCTAssertEqual(e.nextWakeMs, lastPenUp + 2_500)
        XCTAssertEqual(moments(e.tick(at: lastPenUp + 2_499)), [])
        let closed = moments(e.tick(at: lastPenUp + 2_500))
        XCTAssertEqual(closed.count, 1)
        XCTAssertEqual(closed[0].startedAtMs, 1_000)
        XCTAssertEqual(closed[0].endedAtMs, lastPenUp)
        XCTAssertEqual(closed[0].frameToken, 20)
        XCTAssertEqual(closed[0].strokes.count, 20)
    }

    func testAPauseSplitsMoments() {
        var e = armed()
        draw(&e, at: 1_000)
        let first = moments(e.tick(at: 4_000))
        draw(&e, at: 10_000)
        let second = moments(e.tick(at: 13_000))
        XCTAssertEqual(first.map(\.strokes.count), [1])
        XCTAssertEqual(second.map(\.strokes.count), [1], "a moment holds only the strokes of its burst")
        XCTAssertEqual(second[0].startedAtMs, 10_000)
        XCTAssertEqual(e.document.strokes.count, 2, "the ink of both bursts stays on screen")
    }

    func testBurstDoesNotCloseWhileThePenIsDown() {
        var e = armed()
        draw(&e, at: 1_000)
        _ = e.strokeBegan(at: 2_000)
        XCTAssertEqual(e.tick(at: 30_000), [])
        XCTAssertNil(e.nextWakeMs)
        _ = e.strokeEnded(points: points(), at: 30_100)
        XCTAssertEqual(moments(e.tick(at: 32_600)).map(\.endedAtMs), [30_100])
    }

    func testClearAllClosesTheMomentFirst() {
        var e = armed()
        draw(&e, at: 1_000)
        let effects = e.clearAll(at: 1_500)
        XCTAssertEqual(moments(effects).map(\.frameToken), [1])
        XCTAssertEqual(effects.last, .inkChanged)
        XCTAssertTrue(e.document.isEmpty)
        XCTAssertTrue(e.penArmed, "a clear of the app itself (the ink moves to another display) keeps the pen")
    }

    /// The review of build 433: "Make it so that after we clear, we're no longer in pointer
    /// mode. I keep having to do that." Clear all of the person, on the screen, also switches
    /// the pen off, so the next click reaches the window under the ink.
    func testClearAllOfThePersonSwitchesThePenOffOnTheScreen() {
        var e = armed()
        draw(&e, at: 1_000)
        let effects = e.clearAllAndRelease(at: 1_500)
        XCTAssertEqual(moments(effects).map(\.frameToken), [1], "the moment closes with its ink first")
        XCTAssertEqual(Array(effects.suffix(2)), [.inkChanged, .penChanged(false)])
        XCTAssertTrue(e.document.isEmpty)
        XCTAssertFalse(e.penArmed)
        XCTAssertEqual(e.strokeBegan(at: 1_600) + e.strokeEnded(points: points(), at: 1_700), [], "no ink while the pen is off")
        // Undo needs no pen: the cleared ink comes back, and the pen stays off.
        XCTAssertEqual(e.undo(at: 1_800).first, .inkChanged)
        XCTAssertEqual(e.document.strokes.count, 1)
        XCTAssertFalse(e.penArmed)
        // With the pen off already, and nothing to clear, nothing happens.
        var idle = AnnotationEngine(config: .init(expiryMs: 60_000))
        XCTAssertEqual(idle.clearAllAndRelease(at: 100), [])
    }

    /// A whiteboard and a playground exist while the pen is live: there Clear all gives a
    /// clean page and the pen stays on.
    func testClearAllOfThePersonKeepsThePenOnAWhiteboardAndAPlayground() {
        for mode in [CanvasMode.whiteboard, .playground] {
            var e = armed()
            _ = e.setMode(mode, at: 500)
            draw(&e, at: 1_000)
            let effects = e.clearAllAndRelease(at: 1_500)
            XCTAssertFalse(effects.contains(.penChanged(false)), "\(mode)")
            XCTAssertTrue(e.penArmed, "\(mode)")
            XCTAssertTrue(e.document.isEmpty, "\(mode)")
        }
    }

    func testPenOffClosesTheMoment() {
        var e = armed()
        draw(&e, at: 1_000)
        let effects = e.setPen(armed: false, at: 1_200)
        XCTAssertEqual(moments(effects).count, 1)
        XCTAssertEqual(effects.last, .penChanged(false))
        XCTAssertFalse(e.document.isEmpty, "ink stays until it expires")
    }

    func testUndoInABurstTakesANewFrame() {
        var e = armed()
        draw(&e, at: 1_000)
        draw(&e, at: 1_400, y: 0.6)
        XCTAssertEqual(e.undo(at: 1_800), [.inkChanged, .captureFrame(token: 3)])
        let closed = moments(e.tick(at: 4_300))
        XCTAssertEqual(closed.map(\.frameToken), [3])
        XCTAssertEqual(closed[0].strokes.count, 1)
        XCTAssertEqual(closed[0].endedAtMs, 1_800)
    }

    func testAFullyUndoneBurstMakesNoMoment() {
        var e = armed()
        draw(&e, at: 1_000)
        _ = e.undo(at: 1_500)
        XCTAssertEqual(moments(e.tick(at: 10_000)), [])
    }

    func testEraserAloneMakesNoMoment() {
        var e = armed()
        draw(&e, at: 1_000)
        _ = e.tick(at: 4_000)
        e.setTool(.eraser)
        XCTAssertEqual(draw(&e, at: 5_000), [.inkChanged])
        XCTAssertTrue(e.document.isEmpty)
        XCTAssertEqual(moments(e.tick(at: 9_000)), [])
    }

    func testAnEmptyStrokeDoesNotHoldABurstOpen() {
        var e = armed()
        _ = e.strokeBegan(at: 1_000)
        XCTAssertEqual(e.strokeEnded(points: [], at: 1_010), [])
        draw(&e, at: 50_000)
        XCTAssertEqual(moments(e.tick(at: 53_000)).map(\.startedAtMs), [50_000])
    }

    func testPlaygroundSavesNothing() {
        var e = armed()
        _ = e.setMode(.playground, at: 100)
        XCTAssertEqual(draw(&e, at: 1_000), [.inkChanged])
        XCTAssertEqual(moments(e.tick(at: 10_000) + e.finish()), [])
    }

    func testModeChangeClosesTheMomentAndClearsInk() {
        var e = armed()
        draw(&e, at: 1_000)
        let effects = e.setMode(.whiteboard, at: 1_500)
        XCTAssertEqual(moments(effects).map(\.mode), [.screen])
        XCTAssertEqual(effects.last, .modeChanged(.whiteboard))
        XCTAssertTrue(e.document.isEmpty)
        XCTAssertFalse(e.document.canUndo)
    }

    /// The canvas caches the path of a stroke by its id. An id that returns
    /// after a mode change shows the old stroke in place of the new one.
    func testStrokeIdsDoNotReturnAfterAModeChange() {
        var e = armed()
        draw(&e, at: 1_000)
        draw(&e, at: 2_000)
        let before = Set(e.document.strokes.map(\.id))
        _ = e.setMode(.whiteboard, at: 3_000)
        draw(&e, at: 4_000)
        _ = e.setMode(.screen, at: 5_000)
        draw(&e, at: 6_000)
        let after = e.document.strokes.map(\.id)
        XCTAssertEqual(after.count, 1)
        XCTAssertTrue(before.isDisjoint(with: after))
        XCTAssertGreaterThan(after[0], before.max() ?? 0)
    }

    // MARK: Expiry

    func testInkExpiresSixtySecondsAfterTheLastPenUp() {
        var e = armed()
        draw(&e, at: 1_000)
        _ = e.tick(at: 4_000)
        XCTAssertEqual(e.nextWakeMs, 61_100)
        XCTAssertEqual(e.tick(at: 61_099), [])
        XCTAssertEqual(e.tick(at: 61_100), [.inkExpired, .penChanged(false)])
        XCTAssertTrue(e.document.isEmpty)
        XCTAssertFalse(e.penArmed)
        XCTAssertNil(e.nextWakeMs)
    }

    func testANewStrokeRestartsTheTimerForAllInk() {
        var e = armed()
        draw(&e, at: 1_000)
        draw(&e, at: 50_000, y: 0.7)
        XCTAssertEqual(e.tick(at: 61_100).filter { $0 == .inkExpired }, [], "the first stroke stays, because the timer restarted")
        XCTAssertEqual(e.document.strokes.count, 2)
        XCTAssertTrue(e.tick(at: 110_100).contains(.inkExpired))
        XCTAssertTrue(e.document.isEmpty, "all ink goes together")
    }

    func testTimerDoesNotRunWhileThePenIsDown() {
        var e = armed()
        draw(&e, at: 1_000)
        _ = e.strokeBegan(at: 60_000)
        XCTAssertEqual(e.tick(at: 200_000), [])
        _ = e.strokeEnded(points: points(), at: 200_100)
        XCTAssertFalse(e.tick(at: 260_099).contains(.inkExpired))
        XCTAssertTrue(e.tick(at: 260_100).contains(.inkExpired))
    }

    func testExpiryClosesAnOpenMomentBeforeTheInkGoes() {
        var e = armed(expiryMs: 1_000)
        draw(&e, at: 0)
        let effects = e.tick(at: 1_100)
        XCTAssertEqual(moments(effects).count, 1)
        XCTAssertEqual(Array(effects.suffix(2)), [.inkExpired, .penChanged(false)])
    }

    func testUndoRestoresExpiredInkAndRestartsTheTimer() {
        var e = armed()
        draw(&e, at: 1_000)
        _ = e.tick(at: 61_100)
        XCTAssertEqual(e.undo(at: 62_000), [.inkChanged])
        XCTAssertEqual(e.document.strokes.count, 1)
        XCTAssertEqual(e.nextWakeMs, 122_000)
    }

    func testZeroExpiryMeansNever() {
        var e = armed(expiryMs: 0)
        draw(&e, at: 1_000)
        _ = e.tick(at: 4_000)
        XCTAssertNil(e.nextWakeMs)
        XCTAssertEqual(e.tick(at: 9_999_999), [])
        XCTAssertEqual(e.document.strokes.count, 1)
    }

    func testAnIdleArmedPenSwitchesOff() {
        var e = armed()
        XCTAssertEqual(e.tick(at: 60_000), [.penChanged(false)])
    }

    func testInkStillExpiresAfterPenOff() {
        var e = armed()
        draw(&e, at: 1_000)
        _ = e.setPen(armed: false, at: 2_000)
        XCTAssertEqual(e.tick(at: 62_000), [.inkExpired])
    }

    // MARK: Expiry time

    func testExpiresAtFollowsTheLastActivity() {
        var e = armed(expiryMs: 10_000)
        XCTAssertEqual(e.expiresAtMs, 10_000)
        _ = e.strokeBegan(at: 1_000)
        XCTAssertNil(e.expiresAtMs, "no fade while the pen is down")
        _ = e.strokeEnded(points: points(), at: 1_200)
        XCTAssertEqual(e.expiresAtMs, 11_200)
        _ = e.tick(at: 11_200)
        XCTAssertNil(e.expiresAtMs)
        var never = armed(expiryMs: 0)
        draw(&never, at: 0)
        XCTAssertNil(never.expiresAtMs)
    }
}
