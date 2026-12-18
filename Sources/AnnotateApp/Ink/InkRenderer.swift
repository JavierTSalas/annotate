import AnnotateCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What a frame shows behind the ink.
enum InkBackdrop: Sendable {
    case transparent
    case color(CGColor)

    static func forMode(_ mode: CanvasMode) -> InkBackdrop {
        switch mode {
        case .screen: return .transparent
        case .whiteboard: return .color(Theme.paper.cg)
        case .playground: return .color(Theme.playgroundDim.cg)
        }
    }
}

/// The ink on screen at one instant, free of AppKit, so that it can render on
/// any thread.
struct InkSnapshot: @unchecked Sendable {
    var strokes: [[InkPoint]]
    /// Canvas size in points.
    var size: CGSize
    /// Pixels per point.
    var scale: CGFloat
    var backdrop: InkBackdrop
    /// The color and the width of the ink.
    var style = InkStyle.standard
}

/// Renders ink with CoreGraphics. The live view uses the same path code and
/// widths, so a frame matches the screen.
enum InkRenderer {
    static func image(_ snap: InkSnapshot) -> CGImage? {
        let w = max(1, Int((snap.size.width * snap.scale).rounded()))
        let h = max(1, Int((snap.size.height * snap.scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Flip, so that the top-left origin of the ink maps to the top of the image.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: snap.scale, y: -snap.scale)
        if case .color(let color) = snap.backdrop {
            ctx.setFillColor(color)
            ctx.fill(CGRect(origin: .zero, size: snap.size))
        }
        draw(snap.strokes, size: snap.size, in: ctx, style: snap.style)
        return ctx.makeImage()
    }

    static func draw(_ strokes: [[InkPoint]], size: CGSize, in ctx: CGContext, style: InkStyle = .standard) {
        guard !strokes.isEmpty else { return }
        let path = InkPath.make(strokes: strokes, in: size)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.setStrokeColor(Theme.halo.cg)
        ctx.setLineWidth(style.haloWidth(displayHeight: size.height))
        ctx.strokePath()
        ctx.addPath(path)
        ctx.setStrokeColor(style.cg)
        ctx.setLineWidth(style.inkWidth(displayHeight: size.height))
        ctx.strokePath()
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw RenderError.encode
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw RenderError.encode }
        return data as Data
    }

    static func png(_ snap: InkSnapshot) throws -> Data {
        guard let image = image(snap) else { throw RenderError.context }
        return try png(image)
    }

    enum RenderError: Error { case context, encode }
}
