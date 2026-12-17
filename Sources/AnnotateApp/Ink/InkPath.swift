import AnnotateCore
import CoreGraphics

/// Turns pen samples into smooth paths.
///
/// Samples are display fractions with the origin at the top left. Paths are in
/// points of a canvas of `size`, also with the origin at the top left, so a
/// flipped view or a flipped bitmap context draws them as they are.
enum InkPath {
    static func point(_ p: InkPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: p.x * size.width, y: p.y * size.height)
    }

    /// A quadratic spline through the midpoints of the samples. It is smooth,
    /// it passes through the first and last sample, and it costs O(n).
    static func make(_ points: [InkPoint], in size: CGSize) -> CGPath {
        let path = CGMutablePath()
        append(points, in: size, to: path)
        return path
    }

    static func append(_ points: [InkPoint], in size: CGSize, to path: CGMutablePath) {
        guard let first = points.first else { return }
        let p0 = point(first, in: size)
        path.move(to: p0)
        if points.count == 1 {
            // A dot. Round caps draw a zero-length line as a disc.
            path.addLine(to: CGPoint(x: p0.x + 0.01, y: p0.y))
            return
        }
        if points.count == 2 {
            path.addLine(to: point(points[1], in: size))
            return
        }
        for i in 1..<(points.count - 1) {
            let c = point(points[i], in: size)
            let n = point(points[i + 1], in: size)
            path.addQuadCurve(to: CGPoint(x: (c.x + n.x) / 2, y: (c.y + n.y) / 2), control: c)
        }
        path.addLine(to: point(points[points.count - 1], in: size))
    }

    /// One path for many strokes.
    static func make(strokes: [[InkPoint]], in size: CGSize) -> CGPath {
        let path = CGMutablePath()
        for s in strokes { append(s, in: size, to: path) }
        return path
    }
}
