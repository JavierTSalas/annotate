import AnnotateCore
import AppKit

/// Sends mouse events to an overlay window through `NSWindow.sendEvent`.
///
/// The events take the same path as a real mouse: window, hit test, canvas
/// `mouseDown`, `mouseDragged`, `mouseUp`. Posting real system events would
/// need Accessibility permission. This needs none.
@MainActor
enum SyntheticMouse {
    private static var eventNumber = 0

    /// The window point for a sample. Samples have the origin at the top left,
    /// windows at the bottom left.
    static func windowPoint(_ p: InkPoint, in window: NSWindow) -> NSPoint {
        let size = window.frame.size
        return NSPoint(x: p.x * size.width, y: (1 - p.y) * size.height)
    }

    static func send(_ type: NSEvent.EventType, _ p: InkPoint, to window: NSWindow) {
        eventNumber += 1
        guard let event = NSEvent.mouseEvent(
            with: type, location: windowPoint(p, in: window), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: eventNumber, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
        ) else { return }
        window.sendEvent(event)
    }

    /// Draws one stroke. With `intervalMs` above 0 the events keep their real
    /// spacing, so the expiry and moment timers see a human pace.
    static func stroke(_ points: [InkPoint], in window: NSWindow, intervalMs: Int) async {
        guard let first = points.first else { return }
        send(.leftMouseDown, first, to: window)
        for p in points.dropFirst() {
            if intervalMs > 0 { try? await Task.sleep(for: .milliseconds(intervalMs)) }
            send(.leftMouseDragged, p, to: window)
        }
        send(.leftMouseUp, points[points.count - 1], to: window)
    }
}
