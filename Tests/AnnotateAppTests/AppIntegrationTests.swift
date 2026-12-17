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
