import AnnotateCore
import AppKit
import XCTest
@testable import AnnotateApp

@MainActor
final class InkRenderingTests: XCTestCase {
    private let line: [[InkPoint]] = [[InkPoint(x: 0.1, y: 0.5), InkPoint(x: 0.9, y: 0.5)]]

    func testRendererDrawsCoralInkWithADarkHalo() throws {
        let snap = InkSnapshot(strokes: line, size: CGSize(width: 400, height: 250), scale: 1, backdrop: .transparent)
        let px = Pixels(try XCTUnwrap(InkRenderer.image(snap)))
        XCTAssertEqual(px.width, 400)
        XCTAssertTrue(px.isCoral(200, 125), "ink at the center of the line: \(px.rgba(200, 125))")
        // The halo is 2 pt outside the ink on each side: dark and partly opaque.
        let inkHalf = Int(Theme.inkWidth(displayHeight: 250) / 2)
        let halo = px.rgba(200, 125 + inkHalf + 1)
        XCTAssertGreaterThan(halo.a, 60, "halo alpha \(halo)")
        XCTAssertLessThan(halo.r, 60, "halo is dark \(halo)")
        XCTAssertTrue(px.isClear(200, 20), "no ink far from the line")
        XCTAssertTrue(px.isClear(10, 125), "no ink before the line starts")
    }

    func testRendererRespectsTheScaleAndTheTopLeftOrigin() throws {
        let dot = [[InkPoint(x: 0.25, y: 0.2)]]
        let snap = InkSnapshot(strokes: dot, size: CGSize(width: 200, height: 100), scale: 2, backdrop: .transparent)
        let px = Pixels(try XCTUnwrap(InkRenderer.image(snap)))
        XCTAssertEqual(px.width, 400)
        XCTAssertTrue(px.isCoral(100, 40), "a dot near the top: \(px.rgba(100, 40))")
        XCTAssertTrue(px.isClear(100, 160))
    }

    func testWhiteboardFrameHasPaper() throws {
        let snap = InkSnapshot(strokes: line, size: CGSize(width: 100, height: 100), scale: 1,
                               backdrop: .forMode(.whiteboard))
        let px = Pixels(try XCTUnwrap(InkRenderer.image(snap)))
        let paper = px.rgba(50, 5)
        XCTAssertEqual(paper.a, 255)
        XCTAssertGreaterThan(paper.r, 240)
    }

    func testPNGEncodes() throws {
        let snap = InkSnapshot(strokes: line, size: CGSize(width: 64, height: 40), scale: 1, backdrop: .transparent)
        let data = try InkRenderer.png(snap)
        XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
    }

    func testPathPassesThroughTheEnds() {
        let pts = [InkPoint(x: 0, y: 0), InkPoint(x: 0.5, y: 1), InkPoint(x: 1, y: 0)]
        let box = InkPath.make(pts, in: CGSize(width: 100, height: 100)).boundingBoxOfPath
        XCTAssertEqual(box.minX, 0, accuracy: 0.01)
        XCTAssertEqual(box.maxX, 100, accuracy: 0.01)
        XCTAssertGreaterThan(box.maxY, 40, "the curve bends toward the middle sample")
    }

    // MARK: Offscreen snapshot of the live canvas

    private func renderCanvas(_ canvas: InkCanvasView) throws -> Pixels { try Self.pixels(of: canvas) }

    static func pixels(of canvas: InkCanvasView) throws -> Pixels {
        canvas.layoutSubtreeIfNeeded()
        let size = canvas.bounds.size
        let ctx = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                          bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // No flip: the layer origin is at the bottom left, like the bitmap.
        // A stroke near the top of the display must land near the top row.
        try XCTUnwrap(canvas.layer).render(in: ctx)
        return Pixels(try XCTUnwrap(ctx.makeImage()))
    }

    func testCanvasDrawsStrokesLiveStrokeAndEraserPreview() throws {
        let (controller, _, clock) = makeController()
        let canvas = InkCanvasView(frame: NSRect(x: 0, y: 0, width: 400, height: 250), displayID: 1)
        canvas.controller = controller
        controller.observe { _ in canvas.render() }
        controller.setPen(true, display: 1)
        controller.drawLine(y: 0.3, clock: clock)
        var px = try renderCanvas(canvas)
        XCTAssertTrue(px.isCoral(200, 75), "committed stroke: \(px.rgba(200, 75))")
        XCTAssertTrue(px.isClear(200, 200))

        // A live stroke shows before pen-up.
        controller.beginStroke(InkPoint(x: 0.2, y: 0.8), display: 1)
        controller.continueStroke(InkPoint(x: 0.8, y: 0.8))
        px = try renderCanvas(canvas)
        XCTAssertTrue(px.isCoral(200, 200), "live stroke: \(px.rgba(200, 200))")
        controller.endStroke()

        // The eraser dims what it touches, then removes it at pen-up.
        controller.setTool(.eraser)
        // Mouse events arrive about every 0.01 of the display.
        controller.beginStroke(InkPoint(x: 0.5, y: 0.25), display: 1)
        for i in 1...10 { controller.continueStroke(InkPoint(x: 0.5, y: 0.25 + 0.01 * Double(i))) }
        px = try renderCanvas(canvas)
        let dimmed = px.rgba(200, 75)
        XCTAssertGreaterThan(dimmed.a, 0)
        XCTAssertLessThan(dimmed.a, 120, "dimmed under the eraser: \(dimmed)")
        controller.endStroke()
        px = try renderCanvas(canvas)
        XCTAssertTrue(px.isClear(200, 75), "erased")
        XCTAssertTrue(px.isCoral(200, 200), "the other stroke stays")
        XCTAssertEqual(controller.strokes.count, 1)
    }

    func testCanvasShowsOnlyNewStrokesAfterAModeChange() throws {
        // A mode change starts a new document. Old shapes must never come back,
        // even when a stroke id is used again.
        let (controller, _, clock) = makeController()
        let canvas = InkCanvasView(frame: NSRect(x: 0, y: 0, width: 400, height: 250), displayID: 1)
        canvas.controller = controller
        controller.observe { _ in canvas.render() }
        controller.setPen(true, display: 1)
        controller.setMode(.playground, display: 1)
        controller.drawLine(y: 0.3, clock: clock)
        XCTAssertTrue(try renderCanvas(canvas).isCoral(200, 75))

        controller.setMode(.whiteboard, display: 1)
        controller.drawLine(y: 0.8, clock: clock)
        let px = try renderCanvas(canvas)
        XCTAssertTrue(px.isCoral(200, 200), "new stroke: \(px.rgba(200, 200))")
        XCTAssertFalse(px.isCoral(200, 75), "old stroke: \(px.rgba(200, 75))")
        XCTAssertEqual(canvas.cachedPathCount, controller.strokes.count)

        controller.clearAll()
        canvas.render()
        XCTAssertEqual(canvas.cachedPathCount, 0, "no cached paths after clear all")
    }

    func testCanvasOfAnotherDisplayShowsNothing() throws {
        let (controller, _, clock) = makeController()
        let other = InkCanvasView(frame: NSRect(x: 0, y: 0, width: 200, height: 100), displayID: 2)
        other.controller = controller
        controller.setPen(true, display: 1)
        controller.drawLine(y: 0.5, clock: clock)
        other.render()
        XCTAssertTrue(try renderCanvas(other).isClear(100, 50))
    }

    func testGlowAndBackdropFollowThePenAndTheMode() {
        let canvas = InkCanvasView(frame: NSRect(x: 0, y: 0, width: 200, height: 100), displayID: 1)
        XCTAssertFalse(canvas.isGlowing)
        canvas.setPenLive(true, animated: false)
        XCTAssertTrue(canvas.isGlowing)
        canvas.setBackdrop(.whiteboard)
        XCTAssertTrue(canvas.backdropVisible)
        canvas.setBackdrop(nil)
        XCTAssertFalse(canvas.backdropVisible)
    }
}
