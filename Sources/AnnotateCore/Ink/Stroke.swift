import Foundation

public enum Tool: String, Codable, Sendable, CaseIterable {
    case pencil
    case eraser
}

public enum CanvasMode: String, Codable, Sendable, CaseIterable {
    /// Draw over the apps on screen.
    case screen
    /// Draw on an opaque canvas.
    case whiteboard
    /// Practice canvas. Nothing is saved.
    case playground
}

/// One sample of a stroke.
///
/// `x` and `y` are fractions of the display, from 0 to 1, with the origin at
/// the top left. `t` is milliseconds since the stroke began. In JSON a point
/// is the array `[x, y, t]`.
public struct InkPoint: Sendable, Equatable, Codable {
    public var x: Double
    public var y: Double
    public var t: Int

    public init(x: Double, y: Double, t: Int = 0) {
        self.x = InkPoint.round4(x)
        self.y = InkPoint.round4(y)
        self.t = t
    }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        x = try c.decode(Double.self)
        y = try c.decode(Double.self)
        t = try c.decodeIfPresent(Int.self) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(x)
        try c.encode(y)
        try c.encode(t)
    }

    static func round4(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
}

/// One pencil stroke. Eraser strokes are not stored: they remove pencil strokes.
public struct Stroke: Sendable, Equatable, Identifiable, Codable {
    public var id: Int
    public var tool: Tool
    public var points: [InkPoint]

    public init(id: Int, tool: Tool = .pencil, points: [InkPoint]) {
        self.id = id
        self.tool = tool
        self.points = points
    }

    /// `[minX, minY, maxX, maxY]` in display fractions.
    public var bbox: [Double] {
        guard let first = points.first else { return [0, 0, 0, 0] }
        var (minX, minY, maxX, maxY) = (first.x, first.y, first.x, first.y)
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return [minX, minY, maxX, maxY]
    }

    private enum CodingKeys: String, CodingKey { case id, tool, bbox, points }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        tool = try c.decodeIfPresent(Tool.self, forKey: .tool) ?? .pencil
        points = try c.decode([InkPoint].self, forKey: .points)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(tool, forKey: .tool)
        try c.encode(bbox, forKey: .bbox)
        try c.encode(points, forKey: .points)
    }
}

enum InkGeometry {
    /// Distance from point `p` to segment `a`-`b`. `aspect` is width divided
    /// by height, so that distances are measured in units of display height.
    static func distance(_ p: InkPoint, toSegment a: InkPoint, _ b: InkPoint, aspect: Double) -> Double {
        let (px, py) = (p.x * aspect, p.y)
        let (ax, ay) = (a.x * aspect, a.y)
        let (bx, by) = (b.x * aspect, b.y)
        let (dx, dy) = (bx - ax, by - ay)
        let lengthSquared = dx * dx + dy * dy
        var u = 0.0
        if lengthSquared > 0 {
            u = max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / lengthSquared))
        }
        let (cx, cy) = (ax + u * dx, ay + u * dy)
        return ((px - cx) * (px - cx) + (py - cy) * (py - cy)).squareRoot()
    }

    /// True when any sample of `path` comes within `radius` of `stroke`.
    static func path(_ path: [InkPoint], touches stroke: Stroke, radius: Double, aspect: Double) -> Bool {
        guard !stroke.points.isEmpty else { return false }
        let box = stroke.bbox
        let rx = radius / aspect
        for p in path {
            if p.x < box[0] - rx || p.x > box[2] + rx || p.y < box[1] - radius || p.y > box[3] + radius {
                continue
            }
            if stroke.points.count == 1 {
                if distance(p, toSegment: stroke.points[0], stroke.points[0], aspect: aspect) <= radius { return true }
                continue
            }
            for i in 1..<stroke.points.count
            where distance(p, toSegment: stroke.points[i - 1], stroke.points[i], aspect: aspect) <= radius {
                return true
            }
        }
        return false
    }
}
