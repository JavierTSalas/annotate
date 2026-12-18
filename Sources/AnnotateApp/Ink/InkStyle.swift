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
    /// The width of the setting, 1 to 24. 4 is the standard stroke; see `inkWidth(displayHeight:)`.
    var width: Double

    /// The ink of the brand: coral (#FF5B45) with the standard stroke. The first values of the settings give the same.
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

    /// The width of a stroke in points, on a display of this height.
    ///
    /// The standard stroke grows with the display (`Theme.inkWidth`), so that ink looks alike
    /// in the recordings of a laptop and of a large display: 5 pt on a display 1107 pt high.
    /// That is the width the pen had before the setting reached it, and the first value of
    /// the setting (4) still gives exactly it. Another value scales it: 8 is twice as wide.
    func inkWidth(displayHeight: CGFloat) -> CGFloat {
        Theme.inkWidth(displayHeight: displayHeight) * CGFloat(width / Self.standard.width)
    }

    /// The dark halo under the ink is wider by `Theme.haloSpread` on each side.
    func haloWidth(displayHeight: CGFloat) -> CGFloat { inkWidth(displayHeight: displayHeight) + 2 * Theme.haloSpread }
}
