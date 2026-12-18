import AnnotateCore
import AppKit

/// The look of the ink: its color and the width of a stroke.
///
/// It comes from Settings > General. The canvas on screen, the pen pointer and the
/// frames of a recording all draw with the same style, so that a picture matches the screen.
struct InkStyle: Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    /// Width of a stroke in points.
    var width: Double

    /// The ink of the brand: coral (#FF5B45), 4 pt. The first values of the settings give the same.
    static let standard = InkStyle(red: 1, green: Double(0x5B) / 255, blue: Double(0x45) / 255, width: 4)

    init(red: Double, green: Double, blue: Double, width: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.width = min(max(width, 1), 24)
    }

    /// The ink of the settings. A color that does not parse gives the coral of the brand.
    init(_ settings: AnnotateSettings) {
        let rgb = AnnotateSettings.rgb(fromHex: settings.inkColor)
        self.init(red: rgb?.red ?? Self.standard.red, green: rgb?.green ?? Self.standard.green,
                  blue: rgb?.blue ?? Self.standard.blue, width: settings.inkWidth)
    }

    var color: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    var cg: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    var inkWidth: CGFloat { CGFloat(width) }
    /// The dark halo under the ink is wider by `Theme.haloSpread` on each side.
    var haloWidth: CGFloat { CGFloat(width) + 2 * Theme.haloSpread }
}
