import AnnotateCore
import AppKit
import XCTest
@testable import AnnotateApp

/// Renders README images offscreen at 2x on a synthetic backdrop, so no real
/// desktop goes into the repo. Runs only when `ANNOTATE_DOC_IMAGES` names an
/// output folder:
///
///     ANNOTATE_DOC_IMAGES=docs/images swift test --filter DocImageTests
@MainActor
final class DocImageTests: XCTestCase {
    private var outDir: URL!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["ANNOTATE_DOC_IMAGES"], !path.isEmpty else {
            throw XCTSkip("Set ANNOTATE_DOC_IMAGES to render the README images.")
        }
        outDir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        _ = NSApplication.shared
    }

    private let scale: CGFloat = 2

    /// A calm synthetic "app": dark gradient with a few placeholder cards.
    private func drawBackdrop(_ ctx: CGContext, size: CGSize) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let colors = [NSColor(srgbRed: 0.10, green: 0.10, blue: 0.13, alpha: 1).cgColor,
                      NSColor(srgbRed: 0.17, green: 0.16, blue: 0.21, alpha: 1).cgColor] as CFArray
        let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        ctx.setFillColor(NSColor(white: 1, alpha: 0.06).cgColor)
        for (i, w) in [0.62, 0.48, 0.55, 0.36].enumerated() {
            let rect = CGRect(x: size.width * 0.1, y: size.height * (0.72 - 0.14 * CGFloat(i)),
                              width: size.width * w, height: size.height * 0.07)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil))
            ctx.fillPath()
        }
    }

    private func context(_ size: CGSize) throws -> CGContext {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                          bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.scaleBy(x: scale, y: scale)
        return ctx
    }

    private func save(_ ctx: CGContext, _ name: String) throws {
        let image = try XCTUnwrap(ctx.makeImage())
        try InkRenderer.png(image).write(to: outDir.appendingPathComponent(name))
    }

    private func render(_ view: NSView, in ctx: CGContext, at origin: CGPoint) {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        if let layer = view.layer {
            layer.render(in: ctx)
        } else if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            if let cg = rep.cgImage { ctx.draw(cg, in: view.bounds) }
        }
        ctx.restoreGState()
    }

    func testRenderInkOnScreen() throws {
        let size = CGSize(width: 960, height: 600)
        let ctx = try context(size)
        drawBackdrop(ctx, size: size)
        let (controller, _, _) = makeController()
        let canvas = InkCanvasView(frame: NSRect(origin: .zero, size: size), displayID: 1)
        canvas.controller = controller
        controller.setPen(true, display: 1)
        for shape in [(DrawShape.circle, (0.42, 0.33), 0.22), (.arrow, (0.72, 0.55), 0.2), (.underline, (0.3, 0.62), 0.05)] {
            for stroke in shape.0.strokes(center: shape.1, size: shape.2, aspect: 1.6) {
                controller.beginStroke(stroke[0], display: 1)
                for p in stroke.dropFirst() { controller.continueStroke(p) }
                controller.endStroke()
            }
        }
        canvas.render()
        canvas.setPenLive(true, animated: false)
        render(canvas, in: ctx, at: .zero)
        try save(ctx, "ink.png")
    }

    func testRenderWheel() throws {
        let wheel = WheelWindow(layout: Theme.wheelLayout)
        let view = wheel.wheel
        view.highlight(.pencil, animated: false)
        let size = view.bounds.size
        let ctx = try context(CGSize(width: size.width + 80, height: size.height + 80))
        drawBackdrop(ctx, size: CGSize(width: size.width + 80, height: size.height + 80))
        render(view, in: ctx, at: CGPoint(x: 40, y: 40))
        try save(ctx, "wheel.png")
    }

    func testRenderBar() throws {
        let (controller, session, _) = makeController()
        controller.setPen(true, display: 1)
        let bar = FloatingBar(controller: controller, session: session, hotkeyDisplay: "⌃⌥A")
        let window = try XCTUnwrap(NSApp.window(withWindowNumber: bar.number))
        let view = try XCTUnwrap(window.contentView)
        let size = view.bounds.size
        let canvas = CGSize(width: size.width + 64, height: size.height + 64)
        let ctx = try context(canvas)
        drawBackdrop(ctx, size: canvas)
        // The bar material needs the window server, so draw a solid plate under it.
        ctx.setFillColor(Theme.ink900.withAlphaComponent(0.92).cgColor)
        ctx.addPath(CGPath(roundedRect: CGRect(x: 32, y: 32, width: size.width, height: size.height),
                           cornerWidth: 16, cornerHeight: 16, transform: nil))
        ctx.fillPath()
        render(view, in: ctx, at: CGPoint(x: 32, y: 32))
        try save(ctx, "bar.png")
    }

    func testRenderMenuBarMarks() throws {
        let size = CGSize(width: 120, height: 44)
        let ctx = try context(size)
        ctx.setFillColor(NSColor(white: 0.93, alpha: 1).cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        let graphics = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        for (i, filled) in [false, true].enumerated() {
            let image = MarkIcon.image(filled: filled)
            let rect = NSRect(x: 24 + CGFloat(i) * 48, y: 13, width: 18, height: 18)
            image.draw(in: rect)
            NSColor.black.setFill()
            rect.fill(using: .sourceAtop)
        }
        NSGraphicsContext.restoreGraphicsState()
        try save(ctx, "menubar-marks.png")
    }
}
