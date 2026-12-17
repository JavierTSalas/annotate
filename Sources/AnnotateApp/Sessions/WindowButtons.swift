import AppKit

/// Keeps the close, minimize and zoom buttons in the middle of the header row.
///
/// A toolbar can do that too, but on macOS 26 it also blurs the top of each scroll
/// view below it. So the window has no toolbar, and this class moves the buttons.
/// AppKit puts them back when it lays out the title bar, so it watches their frames.
@MainActor
final class WindowButtons: NSObject {
    private weak var window: NSWindow?
    private var moving = false
    static let left: CGFloat = 18
    static let step: CGFloat = 20

    init(_ window: NSWindow) {
        self.window = window
        super.init()
        // Selector observers end by themselves with this object.
        let center = NotificationCenter.default
        for view in [bar, window.standardWindowButton(.closeButton)].compactMap({ $0 }) {
            view.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(changed), name: NSView.frameDidChangeNotification, object: view)
        }
        for name in [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification] {
            center.addObserver(self, selector: #selector(changed), name: name, object: window)
        }
        align()
    }

    @objc private func changed(_ note: Notification) { align() }

    /// The container of the title bar, which is as tall as the bar.
    private var bar: NSView? { window?.standardWindowButton(.closeButton)?.superview?.superview }

    func align() {
        guard !moving, let window, let bar, let frame = bar.superview, !window.styleMask.contains(.fullScreen) else { return }
        moving = true
        defer { moving = false }
        let height = SessionsMetrics.header
        let target = NSRect(x: 0, y: frame.bounds.height - height, width: frame.bounds.width, height: height)
        if bar.frame != target { bar.frame = target }
        for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let button = window.standardWindowButton(kind), let row = button.superview else { continue }
            let middle = row.convert(NSPoint(x: 0, y: frame.bounds.height - height / 2), from: frame).y
            let origin = NSPoint(x: Self.left + CGFloat(i) * Self.step, y: (middle - button.frame.height / 2).rounded())
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }
}
