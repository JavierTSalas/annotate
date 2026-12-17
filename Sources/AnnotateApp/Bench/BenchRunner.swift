import AnnotateCore
import AppKit
import QuartzCore

/// Measures the performance budget inside the app.
///
/// Each sample runs the real code path and ends with `CATransaction.flush()`,
/// so the time includes the layer commit to the window server. Targets come
/// from the design doc, section "Performance budget". The bench runs in the
/// playground, so it saves no moment. It clears the ink.
@MainActor
struct BenchRunner {
    let model: AppModel

    /// One display frame at 60 Hz.
    static let frameMs = 1000.0 / 60

    private static func now() -> Double { CACurrentMediaTime() * 1000 }

    private static func time(_ body: () -> Void) -> Double {
        let t0 = now()
        body()
        CATransaction.flush()
        return now() - t0
    }

    func run(samples n: Int) async -> BenchReport {
        let controller = model.controller
        let driver = model.hotkeyDriver
        let wasPen = controller.penOn
        let wasMode = controller.mode
        let screen = NSScreen.underPointer ?? NSScreen.main ?? NSScreen.screens[0]
        let center = NSPoint(x: screen.frame.midX, y: screen.frame.midY)
        var measures: [BenchReport.Measure] = []

        // Start from the screen mode with the pen off.
        if controller.mode != .screen { controller.setMode(.screen) }
        if controller.penOn { controller.setPen(false) }

        // 1. Hotkey to pen live, and the bar slide start in the same frame.
        // Two untimed cycles first: the first pen-on of a process loads
        // cursors, the bar material and layer backing stores.
        for _ in 0..<2 {
            driver.simulateKeyDown(at: center)
            driver.simulateKeyUp(at: center)
            controller.setPen(false)
            CATransaction.flush()
        }
        var hotkey: [Double] = [], slide: [Double] = []
        for _ in 0..<n {
            let t0 = Self.now()
            driver.simulateKeyDown(at: center)
            CATransaction.flush()
            let t1 = Self.now()
            hotkey.append(t1 - t0)
            if let started = model.bar.lastSlideStartedAt, started * 1000 >= t0 { slide.append(started * 1000 - t0) }
            driver.simulateKeyUp(at: center)
            controller.setPen(false)
            CATransaction.flush()
        }
        measures.append(.init(name: "hotkey_to_pen_live", detail: "Key-down to overlay, glow, cursor and bar committed.",
                              targetMs: 50, samplesMs: hotkey))
        if !slide.isEmpty {
            measures.append(.init(name: "bar_slide_start", detail: "Key-down to the start of the bar slide.",
                                  targetMs: Self.frameMs, samplesMs: slide))
        }

        // 2. Ink: one sample per mouse event, pen-up, undo, redo, clear all.
        controller.setMode(.playground, display: screen.displayID)
        let window = model.overlays.window(for: screen.displayID)
        var sample: [Double] = [], penUp: [Double] = [], undo: [Double] = [], redo: [Double] = [], clear: [Double] = []
        if let window {
            for i in 0..<n {
                let y = 0.1 + 0.8 * Double(i % 40) / 40
                let points = (0..<120).map { k in InkPoint(x: 0.1 + 0.8 * Double(k) / 120, y: y + 0.02 * sin(Double(k) / 6)) }
                SyntheticMouse.send(.leftMouseDown, points[0], to: window)
                for p in points.dropFirst() {
                    sample.append(Self.time { SyntheticMouse.send(.leftMouseDragged, p, to: window) })
                }
                penUp.append(Self.time { SyntheticMouse.send(.leftMouseUp, points[points.count - 1], to: window) })
            }
            for _ in 0..<n {
                undo.append(Self.time { controller.undo() })
                redo.append(Self.time { controller.redo() })
            }
            for _ in 0..<n {
                clear.append(Self.time { controller.clearAll() })
                _ = Self.time { controller.undo() }
            }
            controller.clearAll()
        }
        let strokes = n
        measures.append(.init(name: "ink_sample", detail: "One mouse-dragged event to the live stroke on screen.",
                              targetMs: Self.frameMs, samplesMs: sample))
        measures.append(.init(name: "pen_up", detail: "Mouse-up to the stroke committed, with up to \(strokes) strokes on screen.",
                              targetMs: Self.frameMs, samplesMs: penUp))
        measures.append(.init(name: "undo", detail: "Undo of one stroke to the redraw.", targetMs: Self.frameMs, samplesMs: undo))
        measures.append(.init(name: "redo", detail: "Redo of one stroke to the redraw.", targetMs: Self.frameMs, samplesMs: redo))
        measures.append(.init(name: "clear_all", detail: "Clear all to the redraw.", targetMs: Self.frameMs, samplesMs: clear))

        // 3. Wheel: the hold threshold plus the time to show the wheel.
        var wheel: [Double] = []
        let hold = Double(driver.gesture.config.holdMs)
        for _ in 0..<n {
            driver.simulateKeyDown(at: center)
            wheel.append(hold + Self.time { driver.forceTick() })
            driver.simulateKeyUp(at: center)
        }
        measures.append(.init(name: "wheel_visible", detail: "Key-down to the wheel on screen: the 180 ms hold plus the show.",
                              targetMs: 200, samplesMs: wheel))

        // 4. Mode switch.
        var modes: [Double] = []
        for i in 0..<n {
            modes.append(Self.time { controller.setMode(i.isMultiple(of: 2) ? .whiteboard : .playground,
                                                        display: screen.displayID) })
        }
        measures.append(.init(name: "mode_switch", detail: "Whiteboard to playground and back, backdrop committed.",
                              targetMs: 100, samplesMs: modes))

        // Restore what the person had.
        controller.setMode(.screen)
        if wasMode != .screen { controller.setMode(wasMode, display: screen.displayID) }
        if controller.penOn != wasPen { controller.setPen(wasPen, display: screen.displayID) }
        return BenchReport(measures: measures)
    }
}
