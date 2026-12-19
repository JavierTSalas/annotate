import AnnotateCore
import AppKit
import XCTest
@testable import AnnotateApp

/// Tests with real windows. They need a display, which macOS CI runners have.
@MainActor
final class AppIntegrationTests: XCTestCase {
    private static var shared: AppModel?

    private func model() throws -> AppModel {
        guard NSScreen.main != nil else { throw XCTSkip("No display") }
        _ = NSApplication.shared
        // These tests send events to the overlay windows. The pen tap has its own test.
        PenTap.shared.enabled = false
        if let m = Self.shared { return m }
        let m = AppModel(settings: AnnotateSettings(), sessionsRoot: tempFolder(), showsStatusItem: false)
        Self.shared = m
        return m
    }

    override func tearDown() async throws {
        if let m = Self.shared {
            m.controller.setMode(.screen)
            m.controller.setPen(false)
            m.controller.clearAll()
        }
    }

    func testDrawCommandPutsInkOnScreenThroughTheMousePath() async throws {
        let m = try model()
        let handler = ControlHandler(model: m)
        let strokes = DrawShape.circle.strokes()
        let reply = await handler.handle(ControlRequest(cmd: .draw, strokes: strokes, display: 0, intervalMs: 0))
        XCTAssertTrue(reply.ok, reply.error ?? "")
        XCTAssertEqual(reply.status?.strokes, 1)
        XCTAssertTrue(reply.status?.pen ?? false)
        let window = try XCTUnwrap(m.overlays.window(atIndex: 0))
        XCTAssertTrue(window.capturesMouse, "clicks draw while the pen is live")
        XCTAssertGreaterThan(window.canvas.renderCount, 0)
        XCTAssertEqual(m.controller.strokes.first?.points.count, strokes[0].count)
    }

    func testPenOffPassesClicksThrough() async throws {
        let m = try model()
        let handler = ControlHandler(model: m)
        _ = await handler.handle(ControlRequest(cmd: .pen, value: "on"))
        _ = await handler.handle(ControlRequest(cmd: .pen, value: "off"))
        for window in m.overlays.windows.values { XCTAssertFalse(window.capturesMouse) }
    }

    func testWindowLevelsStackOverlayBarWheel() async throws {
        // NSPanel.isFloatingPanel resets the level to .floating. Keep the
        // levels distinct, so the overlay never takes the bar's clicks.
        let m = try model()
        _ = await ControlHandler(model: m).handle(ControlRequest(cmd: .pen, value: "on"))
        for window in m.overlays.windows.values { XCTAssertEqual(window.level, Levels.overlay) }
        XCTAssertEqual(m.bar.level, Levels.bar)
        XCTAssertEqual(m.wheel.level, Levels.wheel)
        XCTAssertGreaterThan(Levels.bar.rawValue, Levels.overlay.rawValue)
        XCTAssertGreaterThan(Levels.wheel.rawValue, Levels.bar.rawValue)
        _ = await ControlHandler(model: m).handle(ControlRequest(cmd: .pen, value: "off"))
    }

    /// The person opens Annotate, switches the pen on and writes on what they see: the window
    /// of Annotate is in front. The pen writes over it, as over the window of any app.
    func testThePenWritesOverTheMainWindow() async throws {
        let m = try model()
        let screen = try XCTUnwrap(NSScreen.main)
        let overlay = try XCTUnwrap(m.overlays.window(for: screen.displayID))
        // A normal window of the app that shows, as the sessions window does.
        let main = NSWindow(contentRect: NSRect(x: screen.frame.midX - 90, y: screen.frame.midY - 60, width: 180, height: 120),
                            styleMask: [.titled], backing: .buffered, defer: false)
        main.isReleasedWhenClosed = false
        main.orderFrontRegardless()
        defer { main.close() }
        let over = NSPoint(x: main.frame.midX, y: main.frame.midY)
        let beside = NSPoint(x: main.frame.minX - 80, y: main.frame.midY)

        let middle = NSPoint(x: screen.frame.midX, y: screen.frame.midY)
        let ways: [(name: String, on: () -> Void)] = [
            ("the hotkey", { m.hotkeyDriver.simulateKeyDown(at: middle); m.hotkeyDriver.simulateKeyUp(at: middle) }),
            ("the switch of the menu bar panel", { m.controller.togglePen(display: screen.displayID) }),
            ("the pencil of the bar", { m.controller.setTool(.pencil, display: screen.displayID) }),
        ]
        for way in ways {
            XCTAssertFalse(m.controller.penOn, way.name)
            way.on()
            XCTAssertTrue(m.controller.penOn, way.name)
            XCTAssertEqual(main.level, .normal, "\(way.name): the window stays under the ink")
            for (place, point) in [("beside the window", beside), ("over the window", over)] {
                let before = m.controller.strokes.count
                drag(from: point, by: 40)
                XCTAssertEqual(m.controller.strokes.count, before + 1, "\(way.name): a drag \(place) writes a stroke")
                XCTAssertTrue(Self.windowUnder(point) === overlay, "\(way.name): the ink takes the mouse \(place)")
            }
            m.controller.setPen(false)
            m.controller.clearAll()
            XCTAssertEqual(main.level, .normal)
            XCTAssertFalse(Self.windowUnder(beside) === overlay, "pen off: clicks pass through")
            XCTAssertTrue(Self.windowUnder(over) === main, "pen off: the window takes its clicks again")
        }
    }

    /// The switch of the menu bar panel puts the pen on. The ink then covers the screen and the
    /// menu bar, so the panel closes: the next drag is a stroke, not a click on a panel under the ink.
    func testThePanelClosesWhenItPutsThePenOn() throws {
        let m = try model()
        var closed = 0
        let pen = StatusItemController.penActions(controller: m.controller, display: { NSScreen.main?.displayID },
                                                  close: { closed += 1 })
        pen.toggle()
        XCTAssertTrue(m.controller.penOn)
        XCTAssertEqual(closed, 1, "pen on: the panel closes")
        pen.toggle()
        XCTAssertFalse(m.controller.penOn)
        XCTAssertEqual(closed, 1, "pen off: the panel stays")
        pen.setMode(.whiteboard)
        XCTAssertTrue(m.controller.penOn, "a whiteboard puts the pen on")
        XCTAssertEqual(closed, 2)
        m.controller.setMode(.screen)
        m.controller.setPen(false)
        pen.setMode(.screen)
        XCTAssertFalse(m.controller.penOn)
        XCTAssertEqual(closed, 2, "the same mode with the pen off changes nothing")
    }

    /// Onboarding teaches the pen, so its window asks to stay above the ink and takes its clicks.
    func testAWindowThatAsksStaysAboveTheInk() async throws {
        let m = try model()
        let screen = try XCTUnwrap(NSScreen.main)
        let page = NSWindow(contentRect: NSRect(x: screen.frame.midX - 90, y: screen.frame.midY - 60, width: 180, height: 120),
                            styleMask: [.titled], backing: .buffered, defer: false)
        page.isReleasedWhenClosed = false
        page.orderFrontRegardless()
        defer { page.close() }
        let over = NSPoint(x: page.frame.midX, y: page.frame.midY)
        WindowLift.track(page)
        m.controller.setPen(true, display: screen.displayID)
        // In the app the pen tells `WindowLift`. A test has no app, so it passes the state.
        WindowLift.apply(penOn: true)
        XCTAssertEqual(page.level, Levels.bar)
        XCTAssertTrue(Self.windowUnder(over) === page, "the page takes its clicks while the pen is live")
        drag(from: over, by: 40)
        XCTAssertEqual(m.controller.strokes.count, 0, "a click on the page writes nothing")
        m.controller.setPen(false)
        WindowLift.apply(penOn: false)
        XCTAssertEqual(page.level, .normal)
        // The page is over: the window goes back under the ink.
        WindowLift.untrack(page)
        m.controller.setPen(true, display: screen.displayID)
        WindowLift.apply(penOn: true)
        XCTAssertEqual(page.level, .normal)
        XCTAssertTrue(Self.windowUnder(over) === m.overlays.window(for: screen.displayID))
    }

    /// The review of build 433: "Make it so that after we clear, we're no longer in pointer mode.
    /// I keep having to do that." After Clear all (the bar, the wheel, the CLI) the ink is gone,
    /// the pen is off and the next click reaches the window under the ink.
    func testAfterClearAllTheNextClickReachesTheWindow() async throws {
        let m = try model()
        let screen = try XCTUnwrap(NSScreen.main)
        let overlay = try XCTUnwrap(m.overlays.window(for: screen.displayID))
        let main = NSWindow(contentRect: NSRect(x: screen.frame.midX - 90, y: screen.frame.midY - 60, width: 180, height: 120),
                            styleMask: [.titled], backing: .buffered, defer: false)
        main.isReleasedWhenClosed = false
        main.orderFrontRegardless()
        defer { main.close() }
        let over = NSPoint(x: main.frame.midX, y: main.frame.midY)
        let middle = NSPoint(x: screen.frame.midX, y: screen.frame.midY)

        let ways: [(name: String, clear: () async -> Void)] = [
            ("the bar", { m.controller.clearAll() }),
            ("annotate clear", { _ = await ControlHandler(model: m).handle(ControlRequest(cmd: .clear)) }),
            ("the wheel", {
                // Hold the hotkey with the pen on, pick Clear all, let go.
                m.hotkeyDriver.simulateKeyDown(at: middle)
                m.hotkeyDriver.forceTick()
                let angle = WheelLayout.centerAngle(of: .clearAll) * .pi / 180
                let target = NSPoint(x: middle.x + cos(angle) * 80, y: middle.y + sin(angle) * 80)
                m.hotkeyDriver.simulatePointer(target)
                m.hotkeyDriver.simulateKeyUp(at: target)
            }),
        ]
        for way in ways {
            m.controller.setPen(true, display: screen.displayID)
            drag(from: over, by: 40)
            XCTAssertEqual(m.controller.strokes.count, 1, way.name)
            XCTAssertTrue(Self.windowUnder(over) === overlay, "\(way.name): the ink has the mouse while the pen is on")
            await way.clear()
            XCTAssertTrue(m.controller.strokes.isEmpty, "\(way.name): no ink")
            XCTAssertFalse(m.controller.penOn, "\(way.name): the pen is off")
            XCTAssertFalse(overlay.capturesMouse, way.name)
            XCTAssertTrue(Self.windowUnder(over) === main, "\(way.name): the click reaches the window")
            drag(from: over, by: 40)
            XCTAssertTrue(m.controller.strokes.isEmpty, "\(way.name): a drag after Clear all writes nothing")
        }
    }

    /// The review of build 433, at Settings > General: "this doesn't update it right away".
    /// The color and the width of the settings reach the pen at once: the controller, the canvas
    /// on the screen with the ink that is there, and the frames of a recording.
    func testInkColorAndWidthOfTheSettingsReachThePenAtOnce() async throws {
        let m = try model()
        let screen = try XCTUnwrap(NSScreen.main)
        let overlay = try XCTUnwrap(m.overlays.window(for: screen.displayID))
        let first = AnnotateSettings()
        XCTAssertEqual(m.controller.style, InkStyle(first), "the app starts with the ink of its settings")
        XCTAssertEqual(m.controller.style, .standard)
        m.controller.setPen(true, display: screen.displayID)
        drag(from: NSPoint(x: screen.frame.midX, y: screen.frame.midY), by: 60)
        XCTAssertEqual(m.controller.strokes.count, 1)

        var green = first
        green.inkColor = "#32D74B"
        green.inkWidth = 12
        m.apply(old: first, new: green)
        defer { m.apply(old: green, new: first) }
        let style = InkStyle(green)
        XCTAssertEqual(style.width, 12)
        XCTAssertEqual(m.controller.style, style)
        XCTAssertEqual(overlay.canvas.style, style, "the canvas on the screen has it with no new stroke")
        XCTAssertEqual(m.controller.snapshot(size: screen.frame.size, scale: 1).style, style, "and the next frame of a recording")
        // A change of another setting leaves the ink alone.
        var other = green
        other.expirySeconds = 120
        m.apply(old: green, new: other)
        defer { m.apply(old: other, new: green) }
        XCTAssertEqual(m.controller.style, style)
    }

    /// The review of build 433: the pen did not write on the onboarding page. Onboarding is a
    /// page of the main window now. Only its hotkey step keeps the window above the ink, since
    /// the person presses the hotkey there and must still reach the buttons. On every other
    /// step the pen writes over the page, as over any window.
    func testThePenWritesOverOnboardingExceptOnItsHotkeyStep() async throws {
        let m = try model()
        let screen = try XCTUnwrap(NSScreen.main)
        let overlay = try XCTUnwrap(m.overlays.window(for: screen.displayID))
        let page = NSWindow(contentRect: NSRect(x: screen.frame.midX - 90, y: screen.frame.midY - 60, width: 180, height: 120),
                            styleMask: [.titled], backing: .buffered, defer: false)
        page.isReleasedWhenClosed = false
        page.orderFrontRegardless()
        defer { WindowLift.untrack(page); page.close() }
        let over = NSPoint(x: page.frame.midX, y: page.frame.midY)

        for step in OnboardingStep.allCases {
            Onboarding.lift(page, for: step)
            m.controller.setPen(true, display: screen.displayID)
            // In the app the pen tells `WindowLift`. A test has no app, so it passes the state.
            WindowLift.apply(penOn: true)
            let before = m.controller.strokes.count
            drag(from: over, by: 40)
            if step == .hotkey {
                XCTAssertEqual(page.level, Levels.bar, "the hotkey step keeps its buttons in reach")
                XCTAssertTrue(Self.windowUnder(over) === page)
                XCTAssertEqual(m.controller.strokes.count, before, "a click on the hotkey step writes nothing")
            } else {
                XCTAssertEqual(page.level, .normal, "\(step.rawValue): the page stays under the ink")
                XCTAssertTrue(Self.windowUnder(over) === overlay, "\(step.rawValue): the ink takes the mouse over the page")
                XCTAssertEqual(m.controller.strokes.count, before + 1, "\(step.rawValue): a drag over the page writes a stroke")
            }
            m.controller.setPen(false)
            WindowLift.apply(penOn: false)
            m.controller.clearAll()
            XCTAssertEqual(page.level, .normal)
        }
        // Onboarding is over: the window is a window like any other.
        Onboarding.lift(page, for: .hotkey)
        Onboarding.lift(page, for: nil)
        m.controller.setPen(true, display: screen.displayID)
        WindowLift.apply(penOn: true)
        XCTAssertEqual(page.level, .normal)
        XCTAssertTrue(Self.windowUnder(over) === overlay)
    }

    /// The window of the app that a click at a screen point reaches. The window server gives a
    /// click to the window of the highest level that takes the mouse, and in one level to the
    /// one in front. The windows of a test process are not on the screen, so the test applies
    /// the same rule to them.
    /// A36: the pen tap draws on the canvas and drops the click, so the app below never gets the
    /// press, and the overlay keeps ignoring the mouse, so that app never sees the mouse leave.
    func testPenTapDrawsWithoutTakingTheMouseFromTheAppBelow() throws {
        let m = try model()
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let overlay = try XCTUnwrap(m.overlays.window(for: screen.displayID))
        let tap = PenTap.shared
        m.controller.setPen(true, display: screen.displayID)
        // Quartz points: the origin at the top left of the main display.
        func event(_ type: CGEventType, _ x: CGFloat, _ y: CGFloat) -> CGEvent {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)!
        }
        let x = screen.frame.midX, y = screen.frame.height / 2
        XCTAssertTrue(tap.handle(.mouseMoved, event(.mouseMoved, x, y)), "moves reach the app below")
        XCTAssertFalse(tap.handle(.leftMouseDown, event(.leftMouseDown, x, y)), "the press is the pen's")
        XCTAssertFalse(tap.handle(.leftMouseDragged, event(.leftMouseDragged, x + 40, y + 10)))
        XCTAssertFalse(tap.handle(.leftMouseUp, event(.leftMouseUp, x + 40, y + 10)))
        XCTAssertEqual(m.controller.strokes.count, 1)
        let first = try XCTUnwrap(m.controller.strokes.first?.points.first)
        XCTAssertEqual(first.x, Double((x - screen.frame.minX) / screen.frame.width), accuracy: 0.001)
        XCTAssertEqual(first.y, 0.5, accuracy: 0.01)
        XCTAssertTrue(tap.handle(.leftMouseUp, event(.leftMouseUp, x, y)), "a release with no stroke is not the pen's")
        // With the pen off the canvas refuses the stroke, and the tap is off.
        m.controller.setPen(false)
        XCTAssertFalse(overlay.capturesMouse)
        XCTAssertFalse(tap.isActive)
    }

    private static func windowUnder(_ point: NSPoint) -> NSWindow? {
        NSApp.windows.filter { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(point) }
            .min { a, b in
                a.level != b.level ? a.level.rawValue > b.level.rawValue : a.orderedIndex < b.orderedIndex
            }
    }

    /// A drag of the mouse at a screen point. The events go to the window that takes the mouse
    /// there, as a real drag does. No real event is posted.
    private func drag(from start: NSPoint, by distance: CGFloat) {
        guard let window = Self.windowUnder(start) else { return }
        let steps: [(NSEvent.EventType, CGFloat)] = [(.leftMouseDown, 0), (.leftMouseDragged, distance / 2),
                                                     (.leftMouseDragged, distance), (.leftMouseUp, distance)]
        for (number, step) in steps.enumerated() {
            let at = window.convertPoint(fromScreen: NSPoint(x: start.x + step.1, y: start.y + step.1 / 4))
            guard let event = NSEvent.mouseEvent(
                with: step.0, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 9000 + number, clickCount: 1,
                pressure: step.0 == .leftMouseUp ? 0 : 1) else { continue }
            window.sendEvent(event)
        }
    }

    func testTuckedBarSliverTurnsRedWhileRecording() async throws {
        let m = try model()
        _ = await ControlHandler(model: m).handle(ControlRequest(cmd: .pen, value: "off"))
        m.bar.tuck()
        XCTAssertFalse(m.bar.recordEdgeVisible)

        await m.session.startRecording()
        m.bar.refresh()
        XCTAssertTrue(m.session.isRecording)
        XCTAssertTrue(m.bar.recordEdgeVisible, "tucked and recording")
        m.bar.slideIn()
        XCTAssertFalse(m.bar.recordEdgeVisible, "the open bar shows its own timer")
        m.bar.tuck()
        XCTAssertTrue(m.bar.recordEdgeVisible)

        await m.session.stopRecording()
        m.bar.refresh()
        XCTAssertFalse(m.bar.recordEdgeVisible)
    }

    func testStatusListsWindowsForCaptureToExclude() throws {
        let m = try model()
        let s = m.status()
        XCTAssertFalse(s.displays.isEmpty)
        XCTAssertEqual(s.windows.overlays.count, s.displays.count)
        XCTAssertEqual(s.windows.excludedFromCapture.count, 3)
        XCTAssertFalse(s.windows.excludedFromCapture.contains { s.windows.overlays.contains($0) })
    }

    func testHotkeyTapAndWheelSelection() throws {
        let m = try model()
        let d = m.hotkeyDriver
        let p = NSPoint(x: NSScreen.main!.frame.midX, y: NSScreen.main!.frame.midY)
        d.simulateKeyDown(at: p)
        XCTAssertTrue(m.controller.penOn, "key-down arms the pen")
        d.simulateKeyUp(at: p)
        XCTAssertTrue(m.controller.penOn)
        d.simulateKeyDown(at: p)
        d.forceTick()
        XCTAssertTrue(m.wheel.isVisible, "a hold opens the wheel")
        let eraser = WheelLayout.centerAngle(of: .eraser) * .pi / 180
        let target = NSPoint(x: p.x + cos(eraser) * 80, y: p.y + sin(eraser) * 80)
        d.simulatePointer(target)
        d.simulateKeyUp(at: target)
        XCTAssertFalse(m.wheel.isVisible)
        XCTAssertEqual(m.controller.tool, .eraser)
        m.controller.setTool(.pencil)
    }

    func testBenchMeetsTheCeiling() async throws {
        let m = try model()
        let report = await BenchRunner(model: m).run(samples: 15)
        let names = Set(report.measures.map(\.name))
        for name in ["hotkey_to_pen_live", "ink_sample", "pen_up", "undo", "redo", "clear_all", "wheel_visible",
                     "mode_switch"] {
            XCTAssertTrue(names.contains(name), name)
        }
        // CI runners are slow, shared virtual machines, and one sample can stall.
        // The real p95 budget runs on a Mac with `annotate bench`. Here the
        // median of every measure must stay under the 300 ms ceiling.
        for measure in report.measures {
            XCTAssertLessThan(measure.p50Ms, BenchReport.ceilingMs, measure.name)
        }
        print(report.table())
        XCTAssertEqual(m.controller.mode, .screen)
        // The bench strokes must not stay in any canvas cache.
        for window in m.overlays.windows.values {
            window.canvas.render()
            XCTAssertEqual(window.canvas.cachedPathCount, m.controller.strokes.count)
        }
    }
}
