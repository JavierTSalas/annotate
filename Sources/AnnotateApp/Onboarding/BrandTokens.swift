import AnnotateCore
import SwiftUI

/// The brand tokens of `Brand/tokens/annotate-tokens.json`, for onboarding and settings.
enum BrandTokens {
    static let coral = Color(brandHex: 0xFF5B45)
    static let coralHover = Color(brandHex: 0xFF7A66)
    static let coralPress = Color(brandHex: 0xE2412D)
    static let ground = Color(brandHex: 0x0A0A0C)
    static let surface = Color(brandHex: 0x141417)
    static let raised = Color(brandHex: 0x1F1F23)
    static let hairline = Color.white.opacity(0.08)
    static let text = Color(brandHex: 0xF5F5F7)
    static let textSecondary = Color(brandHex: 0xA1A1A8)
    static let textTertiary = Color(brandHex: 0x8A8A93)
    /// Text on coral. Never white: white on coral is 3.1:1.
    static let onCoral = ground
    static let halo = Color(brandHex: 0x0D0D0F).opacity(0.55)
    static let paper = Color(brandHex: 0xF4F2EE)

    // Type
    static let display = Font.system(size: 48, weight: .bold)
    static let title = Font.system(size: 22, weight: .semibold)
    static let body = Font.system(size: 15)
    static let label = Font.system(size: 12, weight: .semibold)
    static let mono = Font.system(size: 13, design: .monospaced)

    // Motion
    static let easeOut = Animation.timingCurve(0.2, 0.9, 0.25, 1, duration: 0.15)
    static func stepChange(reduceMotion: Bool) -> Animation {
        reduceMotion ? .linear(duration: 0.1) : .timingCurve(0.2, 0.9, 0.25, 1, duration: 0.15)
    }

    static let pressScale: CGFloat = 0.96
    static let pressDuration: Double = 0.08

    /// The ink color of the settings.
    static func ink(_ settings: AnnotateSettings) -> Color {
        guard let rgb = AnnotateSettings.rgb(fromHex: settings.inkColor) else { return coral }
        return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}

private extension Color {
    init(brandHex hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// The primary button: coral with dark text.
struct CoralButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(BrandTokens.onCoral)
            .padding(.horizontal, 18)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(configuration.isPressed ? BrandTokens.coralPress : BrandTokens.coral))
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? BrandTokens.pressScale : 1)
            .animation(.easeOut(duration: BrandTokens.pressDuration), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

/// The secondary button: dark with a hairline.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(BrandTokens.text)
            .padding(.horizontal, 18)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(configuration.isPressed ? BrandTokens.raised : BrandTokens.surface))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.14)))
            .scaleEffect(configuration.isPressed ? BrandTokens.pressScale : 1)
            .animation(.easeOut(duration: BrandTokens.pressDuration), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

/// The brand mark: a caret drawn as one stroke, with a fading tail.
struct AnnotateMark: View {
    var color: Color = BrandTokens.coral
    var lineWidth: CGFloat = 2.5

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            var path = Path()
            path.move(to: CGPoint(x: w * 0.16, y: h * 0.82))
            path.addLine(to: CGPoint(x: w * 0.5, y: h * 0.18))
            path.addLine(to: CGPoint(x: w * 0.84, y: h * 0.82))
            context.stroke(path, with: .linearGradient(
                Gradient(colors: [color, color, color.opacity(0.15)]),
                startPoint: CGPoint(x: w * 0.16, y: h * 0.5), endPoint: CGPoint(x: w * 0.84, y: h * 0.82)),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}
