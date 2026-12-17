import AppKit

/// The menu bar glyph: the A of the brand mark, with the geometry of `AnnotateMark`.
///
/// Pen off: an outline A that the menu bar tints. Pen live: the A in its own
/// gradient, so that the live state shows at a glance. Recording: a coral dot at its foot.
@MainActor
enum MarkIcon {
    static let size = NSSize(width: 18, height: 18)

    private static var cache: [Int: NSImage] = [:]

    static func image(filled: Bool, recording: Bool = false) -> NSImage {
        let key = (filled ? 1 : 0) + (recording ? 2 : 0)
        if let hit = cache[key] { return hit }
        // The handler may run off the main thread, so it captures values only.
        let image = NSImage(size: size, flipped: false) { @Sendable _ in
            MarkIcon.draw(live: filled, recording: recording)
            return true
        }
        // A dot has its own color, so only the plain outline is a template.
        image.isTemplate = !filled && !recording
        image.accessibilityDescription = "Annotate" + (filled ? ", pen live" : "") + (recording ? ", recording" : "")
        cache[key] = image
        return image
    }

    /// Draws in an 18 x 18 box, y up.
    nonisolated private static func draw(live: Bool, recording: Bool) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 2.6, y: 3.2))
        path.addLine(to: CGPoint(x: 9, y: 15.2))
        path.addLine(to: CGPoint(x: 15.4, y: 3.2))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(live ? 3 : 2.1)
        ctx.addPath(path)
        if live {
            // The stops of the app icon, from the left foot to the middle of the right leg.
            let colors = [(1, 0x3D, 0x6E), (0.42, 0x5B, 0x45), (0.68, 0x8A, 0x3D), (1, 0xC2, 0x4B)]
                .map { CGColor(srgbRed: 1, green: CGFloat($0.1) / 255, blue: CGFloat($0.2) / 255, alpha: 1) }
            ctx.saveGState()
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray,
                                  locations: [0, 0.42, 0.68, 1]) {
                ctx.drawLinearGradient(g, start: CGPoint(x: 2, y: 0), end: CGPoint(x: 12.2, y: 0),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            ctx.restoreGState()
        } else {
            // With a dot the image is not a template, so the line takes the menu bar's own text color.
            ctx.setStrokeColor(recording ? NSColor.labelColor.cgColor : .black)
            ctx.strokePath()
        }
        guard recording else { return }
        let dot = CGRect(x: 6.4, y: 1.2, width: 5.2, height: 5.2)
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: dot.insetBy(dx: -1.2, dy: -1.2))
        ctx.setBlendMode(.normal)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0x5B / 255, blue: 0x45 / 255, alpha: 1))
        ctx.fillEllipse(in: dot)
    }
}
