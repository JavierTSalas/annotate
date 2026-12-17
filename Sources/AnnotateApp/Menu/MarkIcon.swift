import AppKit

/// The menu bar glyph: a caret "^", the proofreader's insert sign.
///
/// An outline caret when the pen is off, a filled bold caret when the pen is
/// live. Both are 18 x 18 template images, so the menu bar tints them.
@MainActor
enum MarkIcon {
    static let size = NSSize(width: 18, height: 18)

    private static let outline = make(filled: false)
    private static let filled = make(filled: true)

    static func image(filled: Bool) -> NSImage { filled ? Self.filled : outline }

    private static func make(filled: Bool) -> NSImage {
        // The handler may run off the main thread, so it captures values only.
        let image = NSImage(size: size, flipped: false) { @Sendable _ in
            MarkIcon.draw(filled: filled)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = filled ? "Annotate, pen live" : "Annotate"
        return image
    }

    /// Draws in an 18 x 18 box, y up.
    nonisolated private static func draw(filled: Bool) {
        NSColor.black.set()
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        if filled {
            // A solid arrowhead caret with a notch at its foot.
            path.move(to: NSPoint(x: 2.8, y: 3.0))
            path.line(to: NSPoint(x: 9.0, y: 15.4))
            path.line(to: NSPoint(x: 15.2, y: 3.0))
            path.line(to: NSPoint(x: 9.0, y: 7.2))
            path.close()
            path.fill()
            // A thin stroke rounds the corners.
            path.lineWidth = 1.2
            path.stroke()
        } else {
            // One stroke: up to the apex and down again.
            path.move(to: NSPoint(x: 4.2, y: 3.6))
            path.line(to: NSPoint(x: 9.0, y: 14.4))
            path.line(to: NSPoint(x: 13.8, y: 3.6))
            path.lineWidth = 1.6
            path.stroke()
        }
    }
}
