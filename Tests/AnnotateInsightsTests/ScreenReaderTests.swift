import AnnotateCore
import CoreText
import XCTest
@testable import AnnotateInsights

final class ScreenReaderTests: XCTestCase {
    func testReadsTextOfAnImage() throws {
        let text = ScreenReader.text(of: try Self.slide(["Hosting costs doubled", "Q4 forecast"]))
        XCTAssertTrue(text.contains("Hosting costs doubled"), text)
        XCTAssertTrue(text.contains("Q4 forecast"), text)
    }

    func testSampleTimes() {
        XCTAssertEqual(ScreenReader.sampleTimes(durationMs: 0, changesMs: []), [])
        XCTAssertEqual(ScreenReader.sampleTimes(durationMs: 5_000, changesMs: []), [1_000])
        // A window change gets a look soon after it, and a quiet hour one look a minute or so.
        XCTAssertTrue(ScreenReader.sampleTimes(durationMs: 60_000, changesMs: [20_000]).contains(21_200))
        let hour = ScreenReader.sampleTimes(durationMs: 3_600_000, changesMs: (0..<500).map { Int64($0) * 7_000 })
        XCTAssertEqual(hour.count, 60)
        XCTAssertEqual(hour, hour.sorted())
    }

    func testLongMeetingIsReadInParts() {
        let lines = (0..<2_000).map { "[\($0 * 1_000)] Others: line \($0) about the plan and the budget" }
        let parts = OnDeviceInsights.split(lines, size: 7_000)
        XCTAssertLessThanOrEqual(parts.count, 9)
        XCTAssertTrue(parts.allSatisfy { $0.reduce(0) { $0 + $1.count + 1 } <= 7_100 })
        XCTAssertEqual(OnDeviceInsights.split(["a"], size: 7_000), [["a"]])
    }

    /// Black text on white, as on a slide.
    static func slide(_ lines: [String]) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 1200, height: 700, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 700))
        for (i, line) in lines.enumerated() {
            let font = CTFontCreateWithName("Helvetica" as CFString, 64, nil)
            let text = NSAttributedString(string: line, attributes: [.init(kCTFontAttributeName as String): font])
            ctx.textPosition = CGPoint(x: 80, y: 500 - CGFloat(i) * 140)
            CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
        }
        return try XCTUnwrap(ctx.makeImage())
    }
}
