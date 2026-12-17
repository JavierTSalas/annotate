import AppKit

/// Window levels. The overlay sits above full-screen apps. The bar and the
/// wheel sit above the overlay.
enum Levels {
    static let overlay = NSWindow.Level.screenSaver
    static let bar = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
    static let wheel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)

    static let everywhere: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
    ]
}

/// A transparent panel that covers one display. It never takes focus, so the
/// meeting app keeps the keyboard. It passes clicks through when the pen is off.
@MainActor
final class OverlayWindow: NSPanel {
    let canvas: InkCanvasView

    init(screen: NSScreen, displayID: CGDirectDisplayID) {
        canvas = InkCanvasView(frame: NSRect(origin: .zero, size: screen.frame.size), displayID: displayID)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = Levels.overlay
        collectionBehavior = Levels.everywhere
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
        isMovable = false
        acceptsMouseMovedEvents = true
        title = "Annotate ink"
        contentView = canvas
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Clicks draw when true. Clicks reach the apps below when false.
    var capturesMouse: Bool {
        get { !ignoresMouseEvents }
        set { if ignoresMouseEvents == newValue { ignoresMouseEvents = !newValue } }
    }
}
