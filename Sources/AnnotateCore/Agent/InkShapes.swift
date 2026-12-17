import Foundation

/// Names the shape of each stroke, so that a model can read "circle" or
/// "underline" without the raw points. The rules are simple and stable:
///
/// - **circle**: the stroke ends near its start (within 25 % of its box diagonal).
/// - **underline** / **vertical line** / **line**: the path is almost straight
///   (length at most 1.2 times the distance between the ends).
/// - **mark**: a short stroke, for example a tick or an arrow head.
/// - **scribble**: anything else, for example handwriting.
public enum InkShapes {
    public struct Shape: Codable, Sendable, Equatable {
        public var stroke: Int
        public var shape: String
        public var bbox: [Double]
    }

    public static func classify(_ stroke: Stroke) -> String {
        let p = stroke.points
        guard p.count >= 2 else { return "dot" }
        let b = stroke.bbox
        let diag = hypot(b[2] - b[0], b[3] - b[1])
        if diag < 0.06 { return "mark" }
        var length = 0.0
        for i in 1..<p.count { length += hypot(p[i].x - p[i - 1].x, p[i].y - p[i - 1].y) }
        let chord = hypot(p.last!.x - p[0].x, p.last!.y - p[0].y)
        if p.count >= 4, chord <= 0.25 * diag, length >= 2 * diag { return "circle" }
        if length <= 1.2 * chord {
            let (dx, dy) = (abs(p.last!.x - p[0].x), abs(p.last!.y - p[0].y))
            if dy <= dx * 0.27 { return "underline" }
            if dx <= dy * 0.27 { return "vertical line" }
            return "line"
        }
        return "scribble"
    }

    public static func shapes(_ strokes: [Stroke]) -> [Shape] {
        strokes.filter { $0.tool == .pencil && !$0.points.isEmpty }
            .map { Shape(stroke: $0.id, shape: classify($0), bbox: $0.bbox) }
    }

    /// `circle, underline, 2 marks`
    public static func summary(_ strokes: [Stroke]) -> String {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for s in shapes(strokes) {
            if counts[s.shape] == nil { order.append(s.shape) }
            counts[s.shape, default: 0] += 1
        }
        return order.map { name in
            let n = counts[name]!
            return n == 1 ? name : "\(n) \(name)s"
        }.joined(separator: ", ")
    }
}
