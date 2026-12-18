import AnnotateCore
import AppKit
import XCTest
@testable import AnnotateApp

/// The review of build 433, at Settings > General: the person chose green and the thickest
/// width, and the pen went on drawing thin coral. The canvas, the pen pointer and the frames of
/// a recording drew with the coral of the brand at a width of their own; only the small preview
/// in the settings read the two values.
@MainActor
final class InkStyleTests: XCTestCase {
    private let green = InkStyle(red: Double(0x32) / 255, green: Double(0xD7) / 255, blue: Double(0x4B) / 255, width: 12)
    private let line: [[InkPoint]] = [[InkPoint(x: 0.1, y: 0.5), InkPoint(x: 0.9, y: 0.5)]]

    private func isGreen(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.a > 240 && p.r < 90 && p.g > 190 && p.b < 110 }

    func testTheStyleComesFromTheSettings() {
        var settings = AnnotateSettings()
        XCTAssertEqual(InkStyle(settings), .standard, "the first settings give the coral of the brand at 4 pt")
        settings.inkColor = "#32D74B"
        settings.inkWidth = 12
        XCTAssertEqual(InkStyle(settings), green)
        settings.inkColor = "no color"
        XCTAssertEqual(InkStyle(settings), InkStyle(red: InkStyle.standard.red, green: InkStyle.standard.green,
                                                    blue: InkStyle.standard.blue, width: 12),
                       "a color that does not parse gives the coral, and the width stays")
        settings.inkWidth = 400
        XCTAssertEqual(InkStyle(settings).width, 24)
        settings.inkWidth = 0
        XCTAssertEqual(InkStyle(settings).width, 1)
    }

    /// The ink of a person who never moved the slider looks as it did before the setting reached
    /// the pen: the stored width of an old settings file, and a file with no width, give the
    /// stroke that grows with the display, 5 pt on a display 1107 pt high. Only a change of
    /// the person makes it thinner or thicker.
    func testTheWidthOfAnOldSettingsFileDrawsAsBefore() throws {
        let old = try JSONDecoder().decode(AnnotateSettings.self, from: Data(##"{"ink_color": "#32D74B", "ink_width": 4}"##.utf8))
        let none = try JSONDecoder().decode(AnnotateSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(old.inkWidth, 4)
        XCTAssertEqual(none.inkWidth, 4)
        for settings in [old, none] {
            XCTAssertEqual(InkStyle(settings).inkWidth(displayHeight: 1107), 5)
            for height: CGFloat in [250, 900, 1080, 1107, 1440, 2160] {
                XCTAssertEqual(InkStyle(settings).inkWidth(displayHeight: height), Theme.inkWidth(displayHeight: height), "\(height)")
                XCTAssertEqual(InkStyle(settings).haloWidth(displayHeight: height), Theme.haloWidth(displayHeight: height), "\(height)")
            }
        }
        // The slider scales the stroke: 8 is twice the standard, 2 is half of it.
        var wide = old
        wide.inkWidth = 8
        XCTAssertEqual(InkStyle(wide).inkWidth(displayHeight: 1107), 10)
        wide.inkWidth = 2
        XCTAssertEqual(InkStyle(wide).inkWidth(displayHeight: 1107), 2.5)
        wide.inkWidth = 12
        XCTAssertEqual(InkStyle(wide).inkWidth(displayHeight: 1107), 15)
        XCTAssertEqual(InkStyle(wide).haloWidth(displayHeight: 1107), 15 + 2 * Theme.haloSpread)
    }

    func testTheCanvasDrawsWithTheStyleAtOnceAlsoTheInkThatIsThere() throws {
        let (controller, _, clock) = makeController()
        let canvas = InkCanvasView(frame: NSRect(x: 0, y: 0, width: 400, height: 250), displayID: 1)
        canvas.controller = controller
        var changes: [InkController.Change] = []
        controller.observe { changes.append($0); canvas.render() }
        controller.setPen(true, display: 1)
        controller.drawLine(y: 0.3, clock: clock)
        var px = try InkRenderingTests.pixels(of: canvas)
        XCTAssertTrue(px.isCoral(200, 75), "the first ink is coral: \(px.rgba(200, 75))")
        // On a canvas 250 pt high the standard stroke is 3 pt, with 2 pt of halo on each side:
        // 5 points from the middle there is nothing.
        XCTAssertEqual(px.rgba(200, 69).a, 0, "and thin: \(px.rgba(200, 69))")

        changes = []
        controller.style = green
        XCTAssertEqual(changes, [.style], "one change, told to the views")
        px = try InkRenderingTests.pixels(of: canvas)
        XCTAssertTrue(isGreen(px.rgba(200, 75)), "the stroke that was there is green now: \(px.rgba(200, 75))")
        // 12 of the slider is three times the standard stroke: 9 pt here.
        XCTAssertTrue(isGreen(px.rgba(200, 71)), "and thick: \(px.rgba(200, 71))")
        XCTAssertTrue(isGreen(px.rgba(200, 78)), "\(px.rgba(200, 78))")
        let halo = px.rgba(200, 80)
        XCTAssertGreaterThan(halo.a, 60, "the halo is outside the wider ink: \(halo)")
        XCTAssertLessThan(halo.g, 90, "and dark: \(halo)")

        controller.drawLine(y: 0.8, clock: clock)
        px = try InkRenderingTests.pixels(of: canvas)
        XCTAssertTrue(isGreen(px.rgba(200, 200)) && isGreen(px.rgba(200, 203)), "a new stroke: \(px.rgba(200, 200))")

        // The stroke under the pen, before pen-up.
        controller.beginStroke(InkPoint(x: 0.2, y: 0.55), display: 1)
        controller.continueStroke(InkPoint(x: 0.8, y: 0.55))
        px = try InkRenderingTests.pixels(of: canvas)
        XCTAssertTrue(isGreen(px.rgba(200, 137)) && isGreen(px.rgba(200, 141)), "the live stroke: \(px.rgba(200, 137))")
        controller.endStroke()

        // The same style again is no change.
        changes = []
        controller.style = green
        XCTAssertEqual(changes, [])
    }

    func testTheFramesOfARecordingUseTheStyle() throws {
        let snap = InkSnapshot(strokes: line, size: CGSize(width: 400, height: 250), scale: 1, backdrop: .transparent, style: green)
        var px = Pixels(try XCTUnwrap(InkRenderer.image(snap)))
        XCTAssertTrue(isGreen(px.rgba(200, 125)), "\(px.rgba(200, 125))")
        XCTAssertTrue(isGreen(px.rgba(200, 121)) && isGreen(px.rgba(200, 128)), "three times the standard stroke")
        let halo = px.rgba(200, 130)
        XCTAssertGreaterThan(halo.a, 60, "halo \(halo)")
        XCTAssertLessThan(halo.g, 90, "halo \(halo)")
        XCTAssertTrue(px.isClear(200, 136))

        // The frame that the controller hands to a recording has the controller's style.
        let (controller, _, clock) = makeController()
        controller.style = green
        controller.setPen(true, display: 1)
        controller.drawLine(y: 0.5, clock: clock)
        let frame = controller.snapshot(size: CGSize(width: 400, height: 250), scale: 2)
        XCTAssertEqual(frame.style, green)
        px = Pixels(try XCTUnwrap(InkRenderer.image(frame)))
        XCTAssertTrue(isGreen(px.rgba(400, 250)), "\(px.rgba(400, 250))")
        XCTAssertTrue(isGreen(px.rgba(400, 243)), "the width scales with the frame: \(px.rgba(400, 243))")
    }

    func testThePenPointerHasTheColorOfTheInk() throws {
        func center(_ cursor: NSCursor) throws -> (r: Int, g: Int, b: Int, a: Int) {
            let image = try XCTUnwrap(cursor.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let px = Pixels(image)
            return px.rgba(px.width / 2, px.height / 2)
        }
        XCTAssertTrue(isGreen(try center(PenCursor.cursor(tool: .pencil, eraserDiameter: 20, ink: green))))
        let coral = try center(PenCursor.cursor(tool: .pencil, eraserDiameter: 20))
        XCTAssertTrue(coral.r > 230 && coral.g > 70 && coral.g < 120, "the first pointer stays coral: \(coral)")
        // The eraser has no ink, so one pointer serves every color.
        XCTAssertTrue(PenCursor.cursor(tool: .eraser, eraserDiameter: 20, ink: green) === PenCursor.cursor(tool: .eraser, eraserDiameter: 20))
    }
}
