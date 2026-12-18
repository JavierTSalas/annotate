import AnnotateCore
import Observation
import SwiftUI

/// The guide of the window: five cards with a moving picture each, then three
/// highlights on the real buttons. Every step has Skip.
@MainActor
@Observable
final class Guide {
    nonisolated static let seenKey = "SessionsGuideSeen"

    enum Step: Int, CaseIterable {
        case record, draw, names, search, agent
        case showRecord, showSearch, showMeetings

        static let cards: [Step] = [.record, .draw, .names, .search, .agent]
        static let highlights: [Step] = [.showRecord, .showSearch, .showMeetings]
        var isCard: Bool { rawValue < Step.showRecord.rawValue }
    }

    private(set) var step: Step = .record

    init(step: Step = .record) { self.step = step }

    /// The next step. False after the last one.
    @discardableResult
    func next() -> Bool {
        guard let n = Step(rawValue: step.rawValue + 1) else { return false }
        step = n
        return true
    }

    func back() { if let p = Step(rawValue: step.rawValue - 1) { step = p } }
    func go(to step: Step) { self.step = step }
}

/// The buttons that the guide points at.
enum GuideTarget: Hashable { case record, search, meetings }

extension View {
    /// Tells the window where this button is. Cheaper than a preference, which
    /// SwiftUI collects from the whole window again at each change.
    func guideTarget(_ t: GuideTarget, _ state: SessionsState) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { state.guideTargets[t] = $0 }
    }
}

struct GuideView: View {
    let guide: Guide
    let state: SessionsState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            if guide.step.isCard {
                ZStack {
                    Color.black.opacity(0.45).contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true)
                    GuideCard(guide: guide, state: state)
                }
            } else {
                Highlight(guide: guide, rect: target.flatMap { state.guideTargets[$0] }, size: g.size) { state.endGuide() }
            }
        }
        .animation(reduceMotion ? nil : BrandTokens.easeOut, value: guide.step)
        .onChange(of: guide.step) { _, step in
            // The highlights point at the sidebar and at the library.
            if !step.isCard { state.showSidebar = true; state.show(.library) }
        }
        .accessibilityAddTraits(.isModal)
    }

    private var target: GuideTarget? {
        switch guide.step {
        case .showRecord: return .record
        case .showSearch: return .search
        case .showMeetings: return .meetings
        default: return nil
        }
    }
}

/// One card, with the layout of onboarding: picture, title, one line, buttons.
private struct GuideCard: View {
    let guide: Guide
    let state: SessionsState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The head of the sidebar: the mark and the name. Then the dots of the steps.
            HStack(spacing: 6) {
                BrandHead()
                Spacer()
                HStack(spacing: 6) {
                    ForEach(Guide.Step.cards, id: \.self) { s in
                        Capsule().fill(s == guide.step ? Palette.coral : Palette.stroke).frame(width: s == guide.step ? 24 : 6, height: 6)
                    }
                }
                .padding(.trailing, 10)
                .accessibilityHidden(true)
                Button("Skip") { state.endGuide() }.buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.textSecondary)
                    .help("Close the guide. Settings › General opens it again.")
            }
            .accessibilityElement(children: .contain)
            GuidePicture(step: guide.step).id(guide.step)
                .frame(maxWidth: .infinity).frame(height: 220)
                .background(Palette.ground)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline))
                .padding(.top, 18).accessibilityHidden(true)
            // The handwritten face of the brand, as the pen writes it in the tour.
            Text(title).font(BrandTokens.hand(26)).foregroundStyle(Palette.text).padding(.top, 20)
                .accessibilityAddTraits(.isHeader)
            Text(text).font(BrandTokens.body).lineSpacing(3).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            if guide.step == .names { writer.padding(.top, 14) }
            Spacer(minLength: 16)
            HStack {
                if guide.step != .record {
                    Button("Back") { guide.back() }.buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                if guide.step == .agent {
                    Button("Show me where") { guide.next() }.buttonStyle(QuietButton(size: .large))
                    Button("Start using Annotate") { state.endGuide() }.buttonStyle(CoralButton(size: .large))
                } else {
                    Button("Next") { guide.next() }.buttonStyle(CoralButton(size: .large))
                }
            }
        }
        .padding(26)
        .frame(width: 560, height: 510)
        .floating(radius: 18, line: Palette.hairline, shadow: 0.35, blur: 40)
    }

    private var writer: some View {
        let model = state.insights.model
        let provider = state.settings.settings.aiProvider
        let withProvider: String = provider.map { "With \($0.label)" } ?? "With an AI provider"
        let options: [(value: InsightsModel, title: String, symbol: String?, count: Int?)] = [
            (value: .off, title: "Off", symbol: nil, count: nil),
            (value: .device, title: "On this Mac, private", symbol: "lock", count: nil),
            (value: .provider, title: withProvider, symbol: "network", count: nil),
        ]
        return VStack(alignment: .leading, spacing: 8) {
            SegmentedSwitch(options: options, selection: Binding(get: { model }, set: { state.chooseWriter($0) }))
            Text(writerNote(model, provider)).font(.system(size: 12)).foregroundStyle(Palette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The warning comes before the choice: a provider that leaves the Mac says so here, and its
    /// pick opens the sheet with the facts. Nothing is sent before the button of that sheet.
    private func writerNote(_ model: InsightsModel, _ provider: AIProviderID?) -> String {
        switch model {
        case .off: return "No names are written."
        case .device:
            guard let provider else { return "Nothing leaves this Mac. Settings › Smart search has the AI providers." }
            let leaves = state.settings.settings.makeAIProvider()?.leavesDevice ?? false
            return leaves ? "Nothing leaves this Mac. With \(provider.label), text leaves it, and Annotate asks you first."
                : "Nothing leaves this Mac, also with \(provider.label)."
        case .provider: return state.settings.settings.smartSearchLeavesDevice
            ? "The words and the text on screen go to \(provider?.label ?? "the provider"), after your yes."
            : "The provider runs on this Mac. Nothing leaves it."
        }
    }

    private var title: String {
        switch guide.step {
        case .record: return "Record a call or your screen"
        case .draw: return "Draw on what matters"
        case .names: return "Names write themselves"
        case .search: return "Find it by a word or a person"
        default: return "Hand it to your AI agent"
        }
    }

    private var text: String {
        switch guide.step {
        case .record: return "Press Record. Annotate keeps the picture, both sides of the sound, and every word. It works offline too."
        case .draw: return "Press \(hotkey) and draw on any app. Each drawing is saved with the words that were said around it."
        case .names: return "Each session gets a name, a summary and topics from what was said and shown. You can always type your own."
        case .search: return "Press ⌘K. Annotate looks in names, people, words, and in the text that was on the screen."
        default: return "Share › Copy for an AI agent gives it the words and the screenshots. Or connect it once, and it finds sessions by itself."
        }
    }

    private var hotkey: String { HotkeyCenter.Combo.fromSettings(state.settings.settings.hotkey).display }
}

/// A hole in a dark layer around one real button, with a short text next to it.
private struct Highlight: View {
    let guide: Guide
    let rect: CGRect?
    let size: CGSize
    let onEnd: () -> Void

    var body: some View {
        let r = (rect ?? CGRect(x: size.width / 2, y: size.height / 2, width: 1, height: 1)).insetBy(dx: -6, dy: -6)
        let last = guide.step == .showMeetings
        ZStack(alignment: .topLeading) {
            Path { p in
                p.addRect(CGRect(origin: .zero, size: size))
                p.addRoundedRect(in: r, cornerSize: CGSize(width: 12, height: 12))
            }
            .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
            .contentShape(Rectangle())
            .onTapGesture { advance() }
            .accessibilityHidden(true)
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.coral, lineWidth: 2)
                .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY).allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
                Text(text).font(.system(size: 13)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Skip", action: onEnd).buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.textSecondary)
                    Spacer()
                    Button(last ? "Done" : "Next") { advance() }.buttonStyle(CoralButton())
                }
            }
            .padding(16).frame(width: 280)
            .floating(radius: 14, line: Palette.stroke, shadow: 0.3, blur: 24)
            .offset(x: min(max(16, r.minX), size.width - 296), y: min(r.maxY + 12, size.height - 170))
        }
    }

    private func advance() { if !guide.next() { onEnd() } }

    private var title: String {
        switch guide.step {
        case .showRecord: return "Start here"
        case .showSearch: return "Find anything"
        default: return "Only your meetings"
        }
    }

    private var text: String {
        switch guide.step {
        case .showRecord: return "One click records. The same button stops. The A in the menu bar does it too."
        case .showSearch: return "Click, or press ⌘K on any page."
        default: return "This switch shows your calls, what is coming up, and the invites of your calendar."
        }
    }
}

// MARK: Pictures

/// An abstract picture that tells one idea and moves. With Reduce Motion it shows its last frame.
private struct GuidePicture: View {
    let step: Guide.Step
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion)) { context in
            let t = reduceMotion ? 2.6 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4)
            switch step {
            case .record: RecordPicture(t: t)
            case .draw: DrawPicture(t: t)
            case .names: NamesPicture(t: t)
            case .search: SearchPicture(t: t)
            default: AgentPicture(t: t)
            }
        }
    }

    /// 0 before `from`, 1 after `to`, smooth between.
    static func ramp(_ t: Double, _ from: Double, _ to: Double) -> Double {
        let x = min(max((t - from) / (to - from), 0), 1)
        return x * x * (3 - 2 * x)
    }
}

private struct Window<Content: View>: View {
    var width: CGFloat = 300
    var height: CGFloat = 164
    @ViewBuilder let content: Content

    var body: some View {
        content.frame(width: width, height: height)
            .floating(radius: 12, line: Palette.stroke, shadow: 0.18, blur: 18)
    }
}

private struct Bar: View {
    var width: CGFloat
    var strong = false
    var body: some View { Capsule().fill(strong ? Palette.textTertiary.opacity(0.7) : Palette.raised).frame(width: width, height: 8) }
}

private struct RecordPicture: View {
    let t: Double

    var body: some View {
        Window {
            VStack(spacing: 18) {
                HStack(spacing: 26) {
                    face("DR", Palette.others, phase: 0)
                    face("ME", Palette.me, phase: 2)
                }
                HStack(spacing: 4) {
                    ForEach(0..<26, id: \.self) { i in
                        Capsule().fill(i % 9 < 5 ? Palette.others : Palette.me).frame(width: 4, height: height(i))
                    }
                }
                .frame(height: 34)
            }
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 6) {
                Circle().fill(BrandTokens.onCoral).frame(width: 8, height: 8).opacity(pulse)
                Text(String(format: "00:%02d", 12 + Int(t))).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(BrandTokens.onCoral)
            }
            .padding(.horizontal, 10).frame(height: 26).background(Capsule().fill(Palette.coral)).offset(x: 14, y: -12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pulse: Double { 0.55 + 0.45 * cos(t * Double.pi) }

    private func height(_ i: Int) -> CGFloat {
        let n = Double(i)
        let fast: Double = abs(sin(t * Double.pi * 1.5 + n * 0.55)), slow: Double = abs(sin(n * 0.9 + 1))
        return CGFloat(6 + 26 * fast * slow)
    }

    private func face(_ s: String, _ c: Color, phase: Double) -> some View {
        let talks = (t + phase).truncatingRemainder(dividingBy: 4) < 2
        return Text(s).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).frame(width: 54, height: 54)
            .background(Circle().fill(c.opacity(0.85)))
            .overlay(Circle().strokeBorder(c, lineWidth: 2).scaleEffect(talks ? 1.14 : 1).opacity(talks ? 1 : 0))
    }
}

private struct DrawPicture: View {
    let t: Double

    var body: some View {
        let p = GuidePicture.ramp(t, 0.3, 1.5), note = GuidePicture.ramp(t, 1.7, 2.1)
        Window {
            VStack(alignment: .leading, spacing: 12) {
                Bar(width: 120, strong: true)
                HStack(alignment: .bottom, spacing: 12) {
                    ForEach(Array([38, 56, 44, 84, 62, 50].enumerated()), id: \.offset) { i, h in
                        RoundedRectangle(cornerRadius: 4).fill(i == 3 ? Palette.textTertiary.opacity(0.7) : Palette.raised).frame(width: 30, height: CGFloat(h))
                    }
                }
            }
        }
        .overlay {
            Ellipse().trim(from: 0, to: p).stroke(Palette.coral, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                .rotationEffect(.degrees(-80)).frame(width: 106, height: 66).rotationEffect(.degrees(90)).offset(x: 21, y: 18)
        }
        .overlay(alignment: .topTrailing) {
            Text("“Costs doubled here”").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.text)
                .padding(.horizontal, 10).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.raised))
                .offset(x: 44, y: 20).opacity(note)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NamesPicture: View {
    let t: Double
    private let rows = [("Thursday 9:04 AM recording", "Q4 forecast review"), ("Thursday 11:30 AM recording", "Hiring plan with Dana"),
                        ("Wednesday 4:15 PM recording", "Pricing page feedback")]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                let p = GuidePicture.ramp(t, 0.5 + Double(i) * 0.45, 0.9 + Double(i) * 0.45)
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 5).fill(Palette.raised).frame(width: 52, height: 34)
                    ZStack(alignment: .leading) {
                        Text(r.0).font(.system(size: 13)).foregroundStyle(Palette.textTertiary).opacity(1 - p)
                        Text(r.1).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text).opacity(p)
                    }
                    Spacer()
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.coral).opacity(p).scaleEffect(0.6 + 0.4 * p)
                }
                .padding(.horizontal, 10).frame(width: 340, height: 50)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SearchPicture: View {
    let t: Double

    var body: some View {
        let word = "pricing", n = Int(GuidePicture.ramp(t, 0.3, 1.3) * Double(word.count)), found = GuidePicture.ramp(t, 1.4, 1.7)
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.textSecondary)
                Text(word.prefix(n)).foregroundStyle(Palette.text)
                Rectangle().fill(Palette.coral).frame(width: 2, height: 17).offset(x: -8)
                Spacer()
                KeyHint("⌘K")
            }
            .font(.system(size: 15)).padding(.horizontal, 14).frame(height: 44)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            VStack(spacing: 4) {
                row("person", "Dana Ruiz", "4 sessions", on: false)
                row("quote.opening", "“the pricing page is too long”", "12:04", on: true)
                row("macwindow", "Pricing · acme.com", "18:31", on: false)
            }
            .padding(6).opacity(found)
        }
        .frame(width: 350)
        .floating(radius: 12, line: Palette.stroke, shadow: 0.18, blur: 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ symbol: String, _ text: String, _ detail: String, on: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(on ? Palette.coralText : Palette.textSecondary).frame(width: 20)
            Text(text).font(.system(size: 13, weight: on ? .semibold : .regular)).foregroundStyle(Palette.text)
            Spacer()
            Text(detail).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Palette.textTertiary)
        }
        .padding(.horizontal, 8).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? Palette.selection : .clear))
    }
}

private struct AgentPicture: View {
    let t: Double

    var body: some View {
        let go = GuidePicture.ramp(t, 0.4, 1.3), answer = GuidePicture.ramp(t, 1.5, 1.9)
        ZStack {
            HStack(spacing: 96) {
                VStack(alignment: .leading, spacing: 9) {
                    RoundedRectangle(cornerRadius: 6).fill(Palette.raised).frame(width: 120, height: 62)
                        .overlay(Circle().strokeBorder(Palette.coral, lineWidth: 3).frame(width: 34, height: 34))
                    Bar(width: 104, strong: true)
                    Bar(width: 78)
                }
                .padding(12).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline))
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "text.alignleft").font(.system(size: 20)).foregroundStyle(Palette.coral)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(0..<3, id: \.self) { i in
                            HStack(spacing: 7) {
                                Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Palette.others)
                                Bar(width: [84, 66, 76][i], strong: true)
                            }
                            .opacity(GuidePicture.ramp(answer * 3, Double(i), Double(i) + 1))
                        }
                    }
                }
                .padding(14).frame(width: 150, height: 130, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline))
            }
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").font(.system(size: 11))
                Text("session").font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(BrandTokens.onCoral).padding(.horizontal, 11).frame(height: 28).background(Capsule().fill(Palette.coral))
            .offset(x: -72 + 140 * go).opacity(go < 0.02 || go > 0.98 ? 0 : 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
