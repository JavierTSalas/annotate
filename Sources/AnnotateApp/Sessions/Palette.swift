import AnnotateCore
import AppKit
import SwiftUI

/// The colors of the Sessions window, for a light and a dark appearance.
///
/// Each color is a dynamic `NSColor`, so it follows the appearance of the
/// window: the system appearance, or the one that Settings > General picks.
/// Coral stays the one accent. Its text form is darker in light mode,
/// because coral on white is only 3:1.
enum Palette {
    // Surfaces, back to front: the onboarding colors in dark, the same steps in light.
    static let ground = dynamic(light: 0xF7F7F9, dark: 0x0A0A0C)
    static let sidebar = dynamic(light: 0xEFEFF2, dark: 0x101013)
    static let list = dynamic(light: 0xF7F7F9, dark: 0x0A0A0C)
    /// Cards.
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x141417)
    static let raised = dynamic(light: 0xE9E9ED, dark: 0x1F1F23)
    static let field = dynamic(light: 0xFFFFFF, dark: 0x141417)

    static let hairline = line(0.09, 0.08)
    static let stroke = line(0.14, 0.14)
    static let hover = dynamic(light: 0x000000, lightAlpha: 0.045, dark: 0xFFFFFF, darkAlpha: 0.055)
    static let lane = dynamic(light: 0x000000, lightAlpha: 0.06, dark: 0xFFFFFF, darkAlpha: 0.07)
    /// The selected row: a quiet coral tint.
    static let selection = dynamic(light: 0xFF5B45, lightAlpha: 0.12, dark: 0xFF5B45, darkAlpha: 0.16)

    static let text = dynamic(light: 0x17171A, dark: 0xF5F5F7)
    static let textSecondary = dynamic(light: 0x54545B, dark: 0xA8A8B0)
    static let textTertiary = dynamic(light: 0x66666E, dark: 0x8A8A93)

    static let coral = BrandTokens.coral
    /// Coral for text and small glyphs: more than 4.5:1 on every surface.
    static let coralText = dynamic(light: 0xC5311D, dark: 0xFF7A66)
    /// Search hits in the transcript.
    static let highlight = dynamic(light: 0xFF5B45, lightAlpha: 0.22, dark: 0xFF5B45, darkAlpha: 0.35)

    /// Speakers: quiet, so that coral stays for what is live.
    static let me = dynamic(light: 0x255FCB, dark: 0x8AB4FF)
    static let others = dynamic(light: 0x0E7351, dark: 0x7FD1AE)

    /// The video well. Black in both modes, as a player is.
    static let well = Color(.sRGB, red: 0.03, green: 0.03, blue: 0.035)

    static func dynamic(light: UInt32, lightAlpha: Double = 1, dark: UInt32, darkAlpha: Double = 1) -> Color {
        let ns = NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return isDark ? nsColor(dark, darkAlpha) : nsColor(light, lightAlpha)
        }
        return Color(nsColor: ns)
    }

    /// A hairline. It gets stronger with Increase Contrast.
    private static func line(_ light: Double, _ dark: Double) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = [.darkAqua, .accessibilityHighContrastDarkAqua].contains(
                appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]))
            let strong = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            return isDark ? nsColor(0xFFFFFF, strong ? 0.3 : dark) : nsColor(0x000000, strong ? 0.35 : light)
        })
    }

    private static func nsColor(_ hex: UInt32, _ alpha: Double) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// Light, dark, or the system appearance, for every window of the app.
@MainActor
enum AppAppearance {
    /// The AppKit appearance of a setting. Nil follows the system.
    static func nsAppearance(_ mode: AnnotateSettings.Appearance) -> NSAppearance? {
        switch mode {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    /// Sets the appearance of the whole app: Settings, Sessions and the About panel.
    /// The overlay, the bar and the wheel draw their own colors, so they do not change.
    static func apply(_ mode: AnnotateSettings.Appearance) {
        NSApp.appearance = nsAppearance(mode)
    }
}
