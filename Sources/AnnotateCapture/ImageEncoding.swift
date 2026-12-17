import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO

/// Frame to PNG, for moment screenshots.
public enum ImageEncoding {
    // CIContext is thread-safe. Reuse it: creating one costs tens of ms.
    nonisolated(unsafe) private static let context = CIContext(options: [.cacheIntermediates: false])

    /// Converts a video frame (BGRA or 4:2:0) to an sRGB image.
    public static func cgImage(from pixelBuffer: CVPixelBuffer) throws -> CGImage {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let cg = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space) else {
            throw CaptureError.image("cannot convert a \(CVPixelBufferGetWidth(pixelBuffer))x\(CVPixelBufferGetHeight(pixelBuffer)) frame")
        }
        return cg
    }

    /// PNG data of an image.
    public static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else {
            throw CaptureError.image("cannot create a PNG encoder")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CaptureError.image("cannot encode PNG") }
        return data as Data
    }

    /// Reads the pixel size of PNG data. Returns nil when the data is not PNG.
    public static func pngSize(_ data: Data) -> PixelSize? {
        guard data.starts(with: [0x89, 0x50, 0x4E, 0x47]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return PixelSize(width: w, height: h)
    }

    /// Scales an image so its long edge is at most `maxLongEdge`.
    public static func capped(_ image: CGImage, maxLongEdge: Int) -> CGImage {
        let size = VideoSize.capped(width: image.width, height: image.height, maxLongEdge: maxLongEdge)
        guard size.width < image.width || size.height < image.height else { return image }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return ctx.makeImage() ?? image
    }
}
