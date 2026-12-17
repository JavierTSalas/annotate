import AnnotateCore
import SwiftUI

/// A picture of a real Annotate banner, with the words that `Notices` writes.
/// Onboarding and Settings show it before macOS asks.
struct BannerPreview: View {
    enum Style {
        /// On the dark ground of onboarding.
        case onboarding
        /// In a settings card, light or dark.
        case window
    }

    let title: String
    let text: String
    var actions: [NoticeAction] = []
    var style: Style = .onboarding

    /// The banner of a notice, with its own words and buttons.
    init(_ notice: Notice, style: Style = .onboarding) {
        title = notice.title
        text = notice.body
        actions = notice.actions
        self.style = style
    }

    /// Examples for onboarding and Settings, made by the same code as the real banners.
    static let started = Notices.recordingStarted(title: "Q4 forecast review", session: "preview")
    static let saved = Notices.recordingEnded(durationMs: 32 * 60_000, moments: 4, session: "preview")

    private var fill: Color { style == .onboarding ? Color(brandHex: 0x2A2A2F).opacity(0.92) : Palette.raised }
    private var primary: Color { style == .onboarding ? BrandTokens.text : Palette.text }
    private var secondary: Color { style == .onboarding ? BrandTokens.textSecondary : Palette.textSecondary }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AppIconArt.Tile().frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(primary)
                    Spacer(minLength: 8)
                    Text("now").font(.system(size: 11)).foregroundStyle(secondary)
                }
                Text(text).font(.system(size: 13)).foregroundStyle(secondary).lineLimit(2)
                if !actions.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(actions, id: \.id) { a in
                            Text(a.title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(primary)
                                .padding(.horizontal, 9).padding(.vertical, 3)
                                .background(Capsule().fill(Color.white.opacity(style == .onboarding ? 0.1 : 0)))
                                .overlay(Capsule().strokeBorder(style == .onboarding ? .clear : Palette.stroke))
                        }
                    }
                    .padding(.top, 5)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: 340, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(fill))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.09)))
        .shadow(color: .black.opacity(style == .onboarding ? 0.35 : 0.08), radius: 10, y: 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example banner: \(title). \(text)")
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
                Capsule().fill(color).frame(width: 2.5, height: max(2.5, h * 26))
            }
        }
        .frame(height: 28)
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
