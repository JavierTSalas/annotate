import AnnotateCore
import AppKit

/// Colors, sizes and motion of the app.
///
/// Values follow `Brand/tokens/annotate-tokens.json` from the brand workstream.
/// The rule from the design: one signal coral for ink and brand, on near-black.
/// Change values here only. No other file hard-codes a color or a duration.
enum Theme {
    // MARK: Color

    /// The ink and brand color. Brand token: #FF5B45.
    static var coral: NSColor { NSColor(srgbRed: 1.0, green: 0.357, blue: 0.271, alpha: 1) }
    /// The contrast halo under the ink, so that it reads on light and dark content.
    static var halo: NSColor { NSColor(srgbRed: 0.051, green: 0.051, blue: 0.059, alpha: 0.55) }
    /// Near-black of the brand.
    static var ink900: NSColor { NSColor(srgbRed: 0.075, green: 0.07, blue: 0.085, alpha: 1) }
    /// The whiteboard paper.
    static var paper: NSColor { NSColor(srgbRed: 0.975, green: 0.968, blue: 0.955, alpha: 1) }
    /// The playground backdrop over the screen.
    static var playgroundDim: NSColor { NSColor(srgbRed: 0.04, green: 0.035, blue: 0.05, alpha: 0.62) }
    static var recordRed: NSColor { NSColor(srgbRed: 1.0, green: 0.23, blue: 0.19, alpha: 1) }
    /// The recording gradient on the tucked bar sliver, top to bottom.
    static var recordGradientTop: NSColor { NSColor(srgbRed: 1.0, green: 0.42, blue: 0.33, alpha: 1) }
    static var recordGradientBottom: NSColor { NSColor(srgbRed: 0.86, green: 0.07, blue: 0.12, alpha: 1) }

    // MARK: Ink

    /// Ink width as a fraction of display height: about 4 pt on a laptop.
    static let inkWidthFraction: CGFloat = 0.0042
    static let inkMinWidth: CGFloat = 3
    /// Extra halo width on each side of the ink, in points.
    static let haloSpread: CGFloat = 2

    static func inkWidth(displayHeight h: CGFloat) -> CGFloat { max(inkMinWidth, (h * inkWidthFraction).rounded()) }
    static func haloWidth(displayHeight h: CGFloat) -> CGFloat { inkWidth(displayHeight: h) + 2 * haloSpread }

    // MARK: Motion

    /// Bar slide in and out.
    static let slideDuration: TimeInterval = 0.15
    /// Ink fade at expiry.
    static let fadeDuration: TimeInterval = 1.0
    /// Wheel pop in.
    static let wheelDuration: TimeInterval = 0.12
    /// Edge glow in and out.
    static let glowDuration: TimeInterval = 0.12

    // MARK: Glow

    static let glowWidth: CGFloat = 2
    static let glowBlur: CGFloat = 22

    // MARK: Wheel

    /// The wheel is 280 pt wide: a 128 pt radius plus a 12 pt margin.
    static let wheelLayout = WheelLayout(deadZone: 30, radius: 128)
}

extension NSColor {
    var cg: CGColor { cgColor }
}
