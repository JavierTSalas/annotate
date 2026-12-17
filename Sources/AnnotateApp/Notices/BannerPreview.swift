import AnnotateCore
import SwiftUI

/// A picture of a real Annotate banner, with the words that `Notices` writes.
/// Onboarding and Settings show it before macOS asks.
struct BannerPreview: View {
    enum Style {
        /// On the ground of onboarding, light or dark.
        case onboarding
        /// In a settings card, light or dark.
        case window
    }

    let title: String
    let text: String
    var actions: [NoticeAction] = []
    var style: Style = .onboarding

    /// The banner of a notice, with its own words and buttons.
    /// `buttons` false leaves the buttons out, where the room is small.
    init(_ notice: Notice, style: Style = .onboarding, buttons: Bool = true) {
        title = notice.title
        text = notice.body
        actions = buttons ? notice.actions : []
        self.style = style
    }

    /// Examples for onboarding and Settings, made by the same code as the real banners.
    static let started = Notices.recordingStarted(title: "Q4 forecast review", session: "preview")
    static let saved = Notices.recordingEnded(durationMs: 32 * 60_000, moments: 4, session: "preview")

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AppIconArt.Tile().frame(width: 34, height: 34)
            BannerText(title: title, text: text, actions: actions, style: style)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: 340, alignment: .leading)
        .background(BannerShape(style: style))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example banner: \(title). \(text)")
    }
}

/// The colours of a banner picture, from `BrandTokens` and `Palette`.
private struct BannerColors {
    let style: BannerPreview.Style

    var fill: Color { style == .onboarding ? BrandTokens.raised : Palette.raised }
    var primary: Color { style == .onboarding ? BrandTokens.text : Palette.text }
    var secondary: Color { style == .onboarding ? BrandTokens.textSecondary : Palette.textSecondary }
}

private struct BannerShape: View {
    let style: BannerPreview.Style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        // Onboarding: a deep shadow on the dark ground, a light one on the light ground.
        let shadow = style == .onboarding ? Palette.dynamic(light: 0x000000, lightAlpha: 0.1, dark: 0x000000, darkAlpha: 0.35)
            : Color.black.opacity(0.08)
        return shape.fill(BannerColors(style: style).fill)
            .overlay(shape.strokeBorder(BrandTokens.hairline))
            .shadow(color: shadow, radius: 10, y: 4)
    }
}

private struct BannerText: View {
    let title: String
    let text: String
    let actions: [NoticeAction]
    let style: BannerPreview.Style

    var body: some View {
        let colors = BannerColors(style: style)
        return VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(colors.primary)
                Spacer(minLength: 8)
                Text("now").font(.system(size: 11)).foregroundStyle(colors.secondary)
            }
            Text(text).font(.system(size: 13)).foregroundStyle(colors.secondary).lineLimit(1)
            if !actions.isEmpty {
                BannerChips(actions: actions, style: style).padding(.top, 4)
            }
        }
    }
}

private struct BannerChips: View {
    let actions: [NoticeAction]
    let style: BannerPreview.Style

    var body: some View {
        HStack(spacing: 6) {
            ForEach(actions, id: \.id) { action in
                BannerChip(title: action.title, style: style)
            }
        }
    }
}

private struct BannerChip: View {
    let title: String
    let style: BannerPreview.Style

    var body: some View {
        let dark = style == .onboarding
        let fill: Color = dark ? BrandTokens.line(light: 0.06, dark: 0.1) : Color.clear
        let line: Color = dark ? Color.clear : Palette.stroke
        return Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(BannerColors(style: style).primary)
            .padding(.horizontal, 9).padding(.vertical, 2)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(line))
    }
}

/// The shape of a cue, drawn from its own samples: one bar per slice of time.
struct CueShape: View {
    let cue: Cue
    var color: Color = BrandTokens.coral

    private var bars: [CGFloat] { Self.bars(cue) }

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, h in
                Capsule().fill(color).frame(width: 2.5, height: max(2.5, h * 20))
            }
        }
        .frame(height: 22)
        .accessibilityHidden(true)
    }

    @MainActor private static var cache: [Cue: [CGFloat]] = [:]

    /// The peak of each of 28 slices, against the peak of the cue.
    @MainActor static func bars(_ cue: Cue) -> [CGFloat] {
        if let b = cache[cue] { return b }
        let s = CueSynth.render(cue).left
        let n = 28
        let size = max(1, s.count / n)
        let peaks = (0..<n).map { i in s[(i * size)..<min(s.count, (i + 1) * size)].map { abs($0) }.max() ?? 0 }
        let top = peaks.max() ?? 1
        let b = peaks.map { CGFloat(top > 0 ? ($0 / top).squareRoot() : 0) }
        cache[cue] = b
        return b
    }
}
