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
    /// Our own normal windows (onboarding, Settings, Sessions) lifted above
    /// the overlay while the pen is live, so they still take clicks.
    private var lifted: [NSWindow] = []

    init(controller: InkController) {
        self.controller = controller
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
        case .pen, .tool:
            let on = controller.penOn
            for w in windows.values {
                w.capturesMouse = on
                w.canvas.setPenLive(on)
                // The overlays stay ordered in from launch. Reordering them here
                // costs a window-server round trip on the hot path.
                if on, !w.isVisible { w.orderFrontRegardless() }
            }
            if on { windows.values.first { $0.frame.contains(NSEvent.mouseLocation) }?.canvas.updateCursor() }
            if !on { NSCursor.arrow.set() }
            liftOwnWindows(on)
        case .mode:
            let target = controller.display ?? NSScreen.underPointer?.displayID
            for (id, w) in windows {
                w.canvas.setBackdrop(id == target && controller.mode != .screen ? controller.mode : nil)
            }
        }
    }

    private func liftOwnWindows(_ penOn: Bool) {
        if penOn {
            for w in NSApp.windows where w.isVisible && w.level == .normal && !(w is OverlayWindow)
                && !lifted.contains(where: { $0 === w }) {
                w.level = Levels.bar
                lifted.append(w)
            }
        } else {
            for w in lifted where w.level == Levels.bar { w.level = .normal }
            lifted.removeAll()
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
