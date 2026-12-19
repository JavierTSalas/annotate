import AnnotateCore
import AppKit

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// The screen under the mouse pointer, or the main screen.
    static var underPointer: NSScreen? {
        let p = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(p, $0.frame, false) } ?? main ?? screens.first
    }
}

/// One overlay window per display. It keeps them in step with the displays
/// and with the ink controller.
@MainActor
final class OverlayManager {
    private let controller: InkController
    private(set) var windows: [CGDirectDisplayID: OverlayWindow] = [:]
    private var screenObserver: NSObjectProtocol?

    init(controller: InkController) {
        self.controller = controller
        PenTap.shared.overlays = self
        controller.observe { [weak self] change in self?.handle(change) }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        rebuild()
    }

    /// Display ids in screen order. Index 0 is the main display.
    var orderedDisplays: [(index: Int, screen: NSScreen)] {
        NSScreen.screens.enumerated().map { ($0.offset, $0.element) }
    }

    func window(for display: CGDirectDisplayID) -> OverlayWindow? { windows[display] }

    /// The canvas of the display under a point in screen coordinates.
    func canvas(at point: NSPoint) -> InkCanvasView? {
        windows.values.first { NSMouseInRect(point, $0.frame, false) }?.canvas
    }

    /// True while `PenTap` takes the pen's clicks, so the overlays let the mouse through.
    private(set) var tapped = false

    /// Who takes the mouse while the pen is live. On the screen, the pen tap takes the clicks
    /// and the overlays ignore the mouse, so the app below never sees the mouse leave and its
    /// hover menus stay open. The whiteboard and the playground cover the screen: there the
    /// overlay takes the mouse. Without Accessibility the overlay takes it everywhere.
    private func syncCapture() {
        let on = controller.penOn
        tapped = PenTap.shared.setActive(on && controller.mode == .screen)
        for w in windows.values { w.capturesMouse = on && !tapped }
    }

    func window(atIndex index: Int) -> OverlayWindow? {
        let screens = NSScreen.screens
        guard screens.indices.contains(index) else { return nil }
        return windows[screens[index].displayID]
    }

    /// Creates, moves and closes windows to match the displays.
    func rebuild() {
        var seen = Set<CGDirectDisplayID>()
        for screen in NSScreen.screens {
            let id = screen.displayID
            seen.insert(id)
            if let existing = windows[id] {
                if existing.frame != screen.frame { existing.setFrame(screen.frame, display: true) }
            } else {
                let window = OverlayWindow(screen: screen, displayID: id)
                window.canvas.controller = controller
                windows[id] = window
                window.orderFrontRegardless()
            }
        }
        for (id, window) in windows where !seen.contains(id) {
            window.orderOut(nil)
            window.close()
            windows[id] = nil
        }
        syncAll()
    }

    private func syncAll() {
        handle(.pen)
        handle(.mode)
        handle(.ink)
    }

    private func handle(_ change: InkController.Change) {
        switch change {
        case .ink, .display:
            for w in windows.values { w.canvas.render() }
            if change == .display { handle(.mode) }
            updateAspect()
        case .expired:
            if let id = controller.display { windows[id]?.canvas.fadeOutCurrentInk(duration: Theme.fadeDuration) }
            for w in windows.values { w.canvas.render() }
        case .style:
            // The ink on screen takes the new color and width at once, and so does the pen pointer.
            for w in windows.values { w.canvas.apply(controller.style) }
            if controller.penOn { windows.values.first { $0.frame.contains(NSEvent.mouseLocation) }?.canvas.updateCursor() }
        case .pen, .tool:
            let on = controller.penOn
            syncCapture()
            for w in windows.values {
                w.canvas.setPenLive(on)
                // The overlays stay ordered in from launch. Reordering them here
                // costs a window-server round trip on the hot path.
                if on, !w.isVisible { w.orderFrontRegardless() }
            }
            if on { windows.values.first { $0.frame.contains(NSEvent.mouseLocation) }?.canvas.updateCursor() }
            if !on { NSCursor.arrow.set() }
            // The windows of Annotate stay under the ink, as the windows of every app do: the
            // person writes on what they see, and the main window is often what they see.
            // Only a window that must take clicks while the pen is live goes above the ink,
            // and it says so itself. See `WindowLift`.
        case .mode:
            syncCapture()
            let target = controller.display ?? NSScreen.underPointer?.displayID
            for (id, w) in windows {
                w.canvas.setBackdrop(id == target && controller.mode != .screen ? controller.mode : nil)
            }
        }
    }

    private func updateAspect() {
        guard let id = controller.display, let w = windows[id] else { return }
        let size = w.frame.size
        if size.height > 0 { controller.setAspect(Double(size.width / size.height)) }
    }

    /// Clear all fades the ink quickly instead of cutting it.
    func fadeForClear() {
        if let id = controller.display { windows[id]?.canvas.fadeOutCurrentInk(duration: Theme.slideDuration) }
    }
}
