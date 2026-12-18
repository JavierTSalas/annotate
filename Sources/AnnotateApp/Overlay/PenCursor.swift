import AnnotateCore
import AppKit

/// The pen-live cursor: an ink-colored dot for the pencil, a ring for the eraser.
@MainActor
enum PenCursor {
    private static var cache: [String: NSCursor] = [:]

    static func cursor(tool: Tool, eraserDiameter: CGFloat, ink: InkStyle = .standard) -> NSCursor {
        let diameter = tool == .pencil ? 9 : max(12, eraserDiameter.rounded())
        // The dot of the pencil has the color of the ink.
        let key = "\(tool.rawValue)-\(diameter)" + (tool == .pencil ? "-\(ink.red)-\(ink.green)-\(ink.blue)" : "")
        if let cached = cache[key] { return cached }
        let side = diameter + 6
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let r = NSRect(x: 3, y: 3, width: diameter, height: diameter)
            let outer = NSBezierPath(ovalIn: r.insetBy(dx: -1.5, dy: -1.5))
            Theme.halo.withAlphaComponent(0.55).setStroke()
            outer.lineWidth = 1.5
            outer.stroke()
            let shape = NSBezierPath(ovalIn: r)
            switch tool {
            case .pencil:
                ink.color.setFill()
                shape.fill()
                NSColor.white.withAlphaComponent(0.95).setStroke()
                shape.lineWidth = 1.5
                shape.stroke()
            case .eraser:
                NSColor.white.withAlphaComponent(0.18).setFill()
                shape.fill()
                NSColor.white.setStroke()
                shape.lineWidth = 1.5
                shape.stroke()
            }
            _ = rect
            return true
        }
        let cursor = NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
        cache[key] = cursor
        return cursor
    }
}
