import AppKit

/// Colors, sizes and motion of the app.
///
/// These are placeholders until the brand workstream delivers its tokens.
/// The rule from the design: one signal coral for ink and brand, on near-black.
/// Change values here only. No other file hard-codes a color or a duration.
enum Theme {
    // MARK: Color

    /// The ink and brand color. Placeholder coral.
    static var coral: NSColor { NSColor(srgbRed: 1.00, green: 0.42, blue: 0.36, alpha: 1) }
    /// The contrast halo under the ink, so that it reads on light and dark content.
    static var halo: NSColor { NSColor(srgbRed: 0.06, green: 0.05, blue: 0.07, alpha: 0.42) }
    /// Near-black of the brand.
    static var ink900: NSColor { NSColor(srgbRed: 0.075, green: 0.07, blue: 0.085, alpha: 1) }
    /// The whiteboard paper.
    static var paper: NSColor { NSColor(srgbRed: 0.975, green: 0.968, blue: 0.955, alpha: 1) }
    /// The playground backdrop over the screen.
    static var playgroundDim: NSColor { NSColor(srgbRed: 0.04, green: 0.035, blue: 0.05, alpha: 0.62) }
    static var recordRed: NSColor { NSColor(srgbRed: 1.0, green: 0.23, blue: 0.19, alpha: 1) }

    // MARK: Ink

    /// Ink width as a fraction of display height: about 4 pt on a laptop.
    static let inkWidthFraction: CGFloat = 0.0042
    static let inkMinWidth: CGFloat = 3
    /// Extra halo width on each side of the ink, in points.
    static let haloSpread: CGFloat = 2.5

    static func inkWidth(displayHeight h: CGFloat) -> CGFloat { max(inkMinWidth, (h * inkWidthFraction).rounded()) }
    static func haloWidth(displayHeight h: CGFloat) -> CGFloat { inkWidth(displayHeight: h) + 2 * haloSpread }

    // MARK: Motion

    /// Bar slide in and out.
    static let slideDuration: TimeInterval = 0.15
    /// Ink fade at expiry.
    static let fadeDuration: TimeInterval = 1.0
    /// Wheel pop in.
    static let wheelDuration: TimeInterval = 0.09
    /// Edge glow in and out.
    static let glowDuration: TimeInterval = 0.12

    // MARK: Glow

    static let glowWidth: CGFloat = 3
    static let glowBlur: CGFloat = 14
}

extension NSColor {
    var cg: CGColor { cgColor }
}
