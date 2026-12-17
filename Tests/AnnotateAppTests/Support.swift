import AnnotateCore
import AppKit
@testable import AnnotateApp

/// A frame source that returns a fixed 1 x 1 PNG.
struct PixelFrames: FrameProviding {
    func currentFramePNG() async throws -> Data { SessionSimulator.pixelPNG }
}

/// RGBA bytes of an image, for pixel checks.
struct Pixels {
    let width: Int, height: Int
    private let bytes: [UInt8]

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let ctx = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        bytes = data
    }

    /// x and y from the top left.
    func rgba(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        let i = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]), Int(bytes[i + 3]))
    }

    func isCoral(_ x: Int, _ y: Int) -> Bool {
        let p = rgba(x, y)
        return p.a > 240 && p.r > 230 && p.g > 70 && p.g < 120 && p.b > 50 && p.b < 100
    }

    func isClear(_ x: Int, _ y: Int) -> Bool { rgba(x, y).a == 0 }
}

func tempFolder() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// A controller with a fake clock and a session in a temp folder.
@MainActor
func makeController(expiryMs: Int64 = 60_000) -> (InkController, SessionHost, Clock) {
    let config = AnnotationEngine.Config(expiryMs: expiryMs)
    let session = SessionHost(root: tempFolder(), frames: PixelFrames(), config: config)
    let controller = InkController(config: config, session: session)
    let clock = Clock()
    controller.clock = { clock.now }
    return (controller, session, clock)
}

final class Clock: @unchecked Sendable {
    var now: Int64 = 1_000_000
}

extension InkController {
    /// Draws a horizontal stroke on display 1 through the controller.
    func drawLine(y: Double, clock: Clock, display: CGDirectDisplayID = 1) {
        beginStroke(InkPoint(x: 0.2, y: y), display: display)
        for i in 1...10 {
            clock.now += 8
            continueStroke(InkPoint(x: 0.2 + 0.06 * Double(i), y: y))
        }
        clock.now += 8
        endStroke()
    }
}
