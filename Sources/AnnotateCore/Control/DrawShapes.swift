import Foundation

/// Strokes for `annotate draw`. Each shape is made of the pen paths that a
/// person would draw, in display fractions, with one sample every 8 ms.
public enum DrawShape: String, Codable, Sendable, CaseIterable {
    case line
    case circle
    case underline
    case check
    case arrow
    case box
    case zigzag

    /// Time between two samples, in milliseconds. 120 Hz, like a trackpad.
    public static let sampleIntervalMs = 8

    /// - Parameters:
    ///   - center: the center of the shape, in display fractions.
    ///   - size: the height of the shape as a fraction of display height.
    ///   - aspect: display width divided by height, so that a circle is round.
    public func strokes(center: (x: Double, y: Double) = (0.5, 0.5), size: Double = 0.2,
                        aspect: Double = 1.6) -> [[InkPoint]] {
        let h = size / 2
        let w = h / aspect
        func p(_ dx: Double, _ dy: Double) -> (Double, Double) { (center.x + dx * w, center.y + dy * h) }
        switch self {
        case .line:
            return [Self.path([p(-1, 0), p(1, 0)])]
        case .underline:
            return [Self.path([p(-1.6, 0), p(-0.5, 0.06), p(0.6, 0.02), p(1.6, 0.08)])]
        case .circle:
            let steps = 48
            let pts = (0...steps).map { i -> (Double, Double) in
                // Start at the top and overshoot a little, like a hand.
                let a = -Double.pi / 2 + Double(i) / Double(steps) * (2 * Double.pi + 0.25)
                return p(cos(a), sin(a))
            }
            return [Self.path(pts, densify: false)]
        case .check:
            return [Self.path([p(-0.8, 0), p(-0.25, 0.6), p(0.9, -0.8)])]
        case .arrow:
            return [Self.path([p(-1.2, 0.6), p(1, -0.4)]),
                    Self.path([p(0.45, -0.55), p(1, -0.4), p(0.65, 0.1)])]
        case .box:
            return [Self.path([p(-1.4, -0.8), p(1.4, -0.8), p(1.4, 0.8), p(-1.4, 0.8), p(-1.4, -0.8)])]
        case .zigzag:
            return [Self.path((0...6).map { i in p(-1.5 + Double(i) * 0.5, i.isMultiple(of: 2) ? -0.5 : 0.5) })]
        }
    }

    /// Turns corner points into samples about 0.01 apart, clamped to the display.
    static func path(_ corners: [(Double, Double)], densify: Bool = true) -> [InkPoint] {
        var out: [(Double, Double)] = []
        if densify, corners.count > 1 {
            for i in 1..<corners.count {
                let (a, b) = (corners[i - 1], corners[i])
                let length = ((b.0 - a.0) * (b.0 - a.0) + (b.1 - a.1) * (b.1 - a.1)).squareRoot()
                let n = max(2, Int((length / 0.01).rounded(.up)))
                for k in 0..<n {
                    let u = Double(k) / Double(n)
                    out.append((a.0 + (b.0 - a.0) * u, a.1 + (b.1 - a.1) * u))
                }
            }
            out.append(corners[corners.count - 1])
        } else {
            out = corners
        }
        return out.enumerated().map { i, xy in
            InkPoint(x: min(max(xy.0, 0), 1), y: min(max(xy.1, 0), 1), t: i * sampleIntervalMs)
        }
    }

    /// Parses `x,y;x,y;...` into one stroke. Returns nil on bad input.
    public static func parsePoints(_ text: String) -> [InkPoint]? {
        let pairs = text.split(separator: ";").map { $0.split(separator: ",") }
        guard pairs.count >= 1 else { return nil }
        var out: [InkPoint] = []
        for (i, pair) in pairs.enumerated() {
            guard pair.count == 2,
                  let x = Double(pair[0].trimmingCharacters(in: .whitespaces)),
                  let y = Double(pair[1].trimmingCharacters(in: .whitespaces)),
                  (0...1).contains(x), (0...1).contains(y) else { return nil }
            out.append(InkPoint(x: x, y: y, t: i * sampleIntervalMs))
        }
        return out
    }
}
