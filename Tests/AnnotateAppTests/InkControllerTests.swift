import AnnotateCore
import AppKit
import XCTest
@testable import AnnotateApp

@MainActor
final class InkControllerTests: XCTestCase {
    func testABurstBecomesAMomentWithAFrameInTheSessionFolder() async throws {
        let (controller, session, clock) = makeController()
        controller.setPen(true, display: 1)
        controller.drawLine(y: 0.3, clock: clock)
        clock.now += 300
        controller.drawLine(y: 0.4, clock: clock)
        XCTAssertNotNil(session.folder, "the first frame opens a session")
        clock.now += 2_600
        controller.tick()
        await session.drain()
        XCTAssertEqual(session.momentCount, 1)
        let folder = try XCTUnwrap(session.folder)
        await session.end()
        let manifest = try SessionStore.load(folder: folder)
        XCTAssertEqual(manifest.moments.count, 1)
        XCTAssertEqual(manifest.moments[0].strokes.count, 2)
        let shot = try XCTUnwrap(manifest.moments[0].screenshot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(shot).path))
        XCTAssertTrue(SessionVerifier.verify(folder: folder).isValid)
    }

    func testPlaygroundSavesNothing() async {
        let (controller, session, clock) = makeController()
        controller.setMode(.playground, display: 1)
        XCTAssertTrue(controller.penOn, "the playground switches the pen on")
        controller.drawLine(y: 0.5, clock: clock)
        clock.now += 3_000
        controller.tick()
        await session.drain()
        XCTAssertNil(session.folder)
    }

    func testExpiryFadesTheInkSwitchesThePenOffAndLeavesTheWhiteboard() {
        let (controller, _, clock) = makeController(expiryMs: 5_000)
        var changes: [InkController.Change] = []
        controller.observe { changes.append($0) }
        controller.setMode(.whiteboard, display: 1)
        controller.drawLine(y: 0.5, clock: clock)
        XCTAssertEqual(controller.expiresInMs, 5_000)
        clock.now += 5_000
        controller.tick()
        XCTAssertTrue(changes.contains(.expired))
        XCTAssertFalse(controller.penOn)
        XCTAssertEqual(controller.mode, .screen)
        XCTAssertTrue(controller.strokes.isEmpty)
    }

    func testUndoRedoClear() {
        let (controller, _, clock) = makeController()
        controller.setPen(true, display: 1)
        controller.drawLine(y: 0.2, clock: clock)
        controller.drawLine(y: 0.4, clock: clock)
        controller.undo()
        XCTAssertEqual(controller.strokes.count, 1)
        controller.redo()
        XCTAssertEqual(controller.strokes.count, 2)
        controller.clearAll()
        XCTAssertTrue(controller.strokes.isEmpty)
        controller.undo()
        XCTAssertEqual(controller.strokes.count, 2, "clear all is undoable")
    }

    /// Clear all of the bar, the wheel and `annotate clear`: on the screen the pen goes off
    /// with the ink, and the observers hear both. On a whiteboard the pen stays on.
    func testClearAllSwitchesThePenOffOnTheScreenAndNotOnAWhiteboard() throws {
        let (controller, _, clock) = makeController()
        var changes: [InkController.Change] = []
        controller.observe { changes.append($0) }
        controller.setPen(true, display: 1)
        controller.drawLine(y: 0.2, clock: clock)
        changes = []
        controller.clearAll()
        XCTAssertTrue(controller.strokes.isEmpty)
        XCTAssertFalse(controller.penOn, "screen: the pen goes off with the ink")
        let ink = try XCTUnwrap(changes.firstIndex(of: .ink)), pen = try XCTUnwrap(changes.firstIndex(of: .pen))
        XCTAssertLessThan(ink, pen, "the ink goes first, then the pen: \(changes)")
        XCTAssertFalse(controller.beginStroke(InkPoint(x: 0.5, y: 0.5), display: 1), "a drag writes nothing now")

        controller.setMode(.whiteboard, display: 1)
        XCTAssertTrue(controller.penOn)
        controller.drawLine(y: 0.4, clock: clock)
        controller.clearAll()
        XCTAssertTrue(controller.strokes.isEmpty)
        XCTAssertTrue(controller.penOn, "whiteboard: a clean page, and the pen stays on")
        XCTAssertEqual(controller.mode, .whiteboard)

        // The ink that moves to another display is cleared by the app, not by the person: the pen stays on.
        controller.setMode(.screen)
        controller.setPen(true, display: 1)
        controller.drawLine(y: 0.6, clock: clock, display: 1)
        controller.drawLine(y: 0.6, clock: clock, display: 2)
        XCTAssertTrue(controller.penOn)
        XCTAssertEqual(controller.strokes.count, 1)
    }

    func testDrawingOnAnotherDisplayMovesTheInk() {
        let (controller, _, clock) = makeController()
        controller.setPen(true, display: 1)
        controller.drawLine(y: 0.2, clock: clock)
        controller.drawLine(y: 0.5, clock: clock, display: 2)
        XCTAssertEqual(controller.display, 2)
        XCTAssertEqual(controller.strokes.count, 1)
    }

    func testPenOffCancelsAStrokeInProgress() {
        let (controller, _, _) = makeController()
        controller.setPen(true, display: 1)
        controller.beginStroke(InkPoint(x: 0.1, y: 0.1), display: 1)
        controller.continueStroke(InkPoint(x: 0.5, y: 0.1))
        controller.setPen(false)
        XCTAssertFalse(controller.isDrawing)
        XCTAssertTrue(controller.strokes.isEmpty)
    }

    func testChoosingAToolArmsThePen() {
        let (controller, _, _) = makeController()
        controller.setTool(.eraser, display: 1)
        XCTAssertTrue(controller.penOn)
        XCTAssertEqual(controller.tool, .eraser)
    }
}

@MainActor
final class ScreenContextAppTests: XCTestCase {
    func testMomentKeepsTheScreenAtPenUp() async throws {
        let (controller, session, clock) = makeController()
        let screen = ScreenContext(app: "Google Chrome", bundleId: "com.google.Chrome", window: "Plan",
                                   url: "https://example.com/plan")
        session.screenAtFrame = { screen }
        controller.setPen(true, display: 1)
        controller.drawLine(y: 0.3, clock: clock)
        clock.now += 3_000
        controller.tick()
        await session.drain()
        let folder = try XCTUnwrap(session.folder)
        let manifest = try SessionStore.load(folder: folder)
        XCTAssertEqual(manifest.moments.first?.screen, screen)
        await session.end()
    }

    func testStopReasonGoesToSessionEnded() async throws {
        let (controller, session, clock) = makeController()
        await session.startRecording()
        controller.setPen(true, display: 1)
        controller.drawLine(y: 0.3, clock: clock)
        clock.now += 3_000
        controller.tick()
        await session.drain()
        let folder = try XCTUnwrap(session.folder)
        await session.stopRecording(reason: "bar")
        let events = try String(contentsOf: folder.appendingPathComponent("events.jsonl"), encoding: .utf8)
        let ended = try XCTUnwrap(events.split(separator: "\n").last { $0.contains("session_ended") })
        XCTAssertTrue(ended.contains("\"reason\":\"bar\""), String(ended))
    }

    func testNoScreenEventsWhileTheSessionEnds() async throws {
        // Capture can take seconds to stop. The screen watcher reads
        // `liveStore`, which is nil from the start of `end()`.
        let (_, session, _) = makeController()
        let capture = SlowCapture()
        session.capture = capture
        await session.startRecording()
        XCTAssertNotNil(session.liveStore)
        capture.onStop = { [weak session] in
            MainActor.assumeIsolated {
                XCTAssertTrue(session?.isEnding ?? false)
                XCTAssertNil(session?.liveStore, "no events while capture stops")
            }
        }
        await session.stopRecording()
        XCTAssertTrue(capture.stopped)
        XCTAssertFalse(session.isEnding)
        XCTAssertNil(session.liveStore)
    }

    func testProbeKnowsTheBrowsersAndReadsTheWindowList() {
        XCTAssertTrue(ScreenProbe.isBrowser("com.google.Chrome"))
        XCTAssertTrue(ScreenProbe.isBrowser("com.apple.Safari"))
        XCTAssertFalse(ScreenProbe.isBrowser("com.apple.finder"))
        // No window of a process that does not exist.
        XCTAssertNil(ScreenProbe.windowTitle(pid: 999_999))
    }
}

@MainActor
private final class SlowCapture: SessionCapture {
    var onStop: (() -> Void)?
    private(set) var stopped = false

    func start(store: SessionStore) async throws {}

    func stop() async -> Int64? {
        onStop?()
        stopped = true
        return nil
    }
}
