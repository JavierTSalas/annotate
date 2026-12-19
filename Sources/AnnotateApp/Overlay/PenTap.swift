import AnnotateCore
import AppKit
import ApplicationServices

/// Takes the pen's clicks before they reach the app below, so that the overlay can keep
/// ignoring the mouse while the pen is live.
///
/// Why: when the overlay starts to take the mouse, the window server moves the pointer
/// from the app below to the overlay. The app sees the mouse leave. A menu that opens on
/// hover (a sidebar, a tooltip, a dropdown of a web page) closes the moment the hotkey
/// switches the pen on, and the person cannot circle it.
///
/// With this tap the overlay stays out of the way: moves still go to the app below, so its
/// hover state holds. Mouse buttons and the scroll wheel are taken here and never reach
/// that app, as with a captured overlay. A left press over a display starts a stroke on its
/// canvas. Clicks over a window of Annotate above the ink (the bar, the wheel) pass through.
///
/// An event tap that drops events needs Accessibility permission. Without it `setActive`
/// returns false, and the overlay takes the mouse as before.
@MainActor
final class PenTap {
    static let shared = PenTap()

    /// The canvas of each display and the windows that take clicks above the ink.
    weak var overlays: OverlayManager?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// The canvas that holds the stroke between a press and its release.
    private weak var stroking: InkCanvasView?

    /// True while the tap takes events.
    private(set) var isActive = false

    /// False keeps the tap off: the overlay takes the mouse. Window tests that send events to the
    /// overlay set it, so that a test runner with Accessibility behaves like one without.
    var enabled = true

    /// True when macOS lets Annotate drop events: Accessibility is allowed.
    static var isAllowed: Bool { AXIsProcessTrusted() }

    /// Shows the macOS prompt for Accessibility. The person allows it in System Settings.
    static func askForPermission() {
        // The value of `kAXTrustedCheckOptionPrompt`. The global is not concurrency-safe in Swift 6.
        let key = "AXTrustedCheckOptionPrompt"
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Switches the tap on or off. Returns true when it is on.
    ///
    /// The tap is made once, at the first pen, and then only enabled and disabled: that is
    /// cheap on the hot path of the hotkey. While it is disabled, no event passes through it.
    @discardableResult
    func setActive(_ on: Bool) -> Bool {
        guard on else {
            if let stroking { stroking.endTappedStroke(at: nil) }
            stroking = nil
            if let tap, isActive { CGEvent.tapEnable(tap: tap, enable: false) }
            isActive = false
            return false
        }
        guard enabled else { return false }
        if tap == nil, !make() { return false }
        guard let tap else { return false }
        CGEvent.tapEnable(tap: tap, enable: true)
        isActive = CGEvent.tapIsEnabled(tap: tap)
        return isActive
    }

    private func make() -> Bool {
        guard Self.isAllowed else { return false }
        let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                    .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged,
                                    .scrollWheel, .mouseMoved]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: penTapCallback, userInfo: nil) else { return false }
        CGEvent.tapEnable(tap: port, enable: false)
        let src = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        tap = port
        source = src
        return true
    }

    /// Decides for one event. Returns false to drop it.
    /// - Parameter location: the event's location in Quartz points (origin at the top left).
    func handle(_ type: CGEventType, at location: CGPoint) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS switches a slow tap off. Switch it back on while the pen is live.
            if let tap, isActive { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        default: break
        }
        let point = Self.appKitPoint(location)
        switch type {
        case .mouseMoved:
            overlays?.canvas(at: point)?.updateCursor()
            return true
        case .leftMouseDown:
            guard stroking == nil, !overAnnotateWindow(point), let canvas = overlays?.canvas(at: point) else {
                return true
            }
            if canvas.beginTappedStroke(at: point) { stroking = canvas }
            return false
        case .leftMouseDragged:
            guard let stroking else { return true }
            stroking.continueTappedStroke(at: point)
            return false
        case .leftMouseUp:
            guard let stroking else { return true }
            stroking.endTappedStroke(at: point)
            self.stroking = nil
            return false
        default:
            // Other buttons and the wheel: the overlay took them before, and they did nothing.
            if overAnnotateWindow(point) || overlays?.canvas(at: point) == nil { return true }
            return false
        }
    }

    /// A window of Annotate that sits above the ink and takes clicks: the bar, the wheel, a lifted window.
    private func overAnnotateWindow(_ point: NSPoint) -> Bool {
        NSApp.windows.contains { w in
            w.isVisible && !w.ignoresMouseEvents && w.level > Levels.overlay && w.frame.contains(point)
        }
    }

    /// Quartz points have the origin at the top left of the main display. AppKit points have it at the bottom left.
    static func appKitPoint(_ p: CGPoint) -> NSPoint {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return NSPoint(x: p.x, y: height - p.y)
    }
}

private func penTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                            userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    // The source runs on the main run loop.
    // Only values cross to the main actor: the event itself stays here.
    let location = event.location
    let keep = MainActor.assumeIsolated { PenTap.shared.handle(type, at: location) }
    return keep ? Unmanaged.passUnretained(event) : nil
}
