import AnnotateCore
import SwiftUI

/// The guide card on the demo review: four steps with progress dots, in the onboarding style.
/// Closed by default; "Agent guide" in the header opens it. It wears the mark and the hand of the brand.
/// It has a place of its own in the layout (at the bottom of the side panel, beside it in a narrow
/// window, or beside the stage with no panel), so it covers neither the title nor the drawing,
/// the stage keeps its width, and the Work tab stays in view while the checks light up.
/// The words, the buttons and the state of each step come from `AgentGuide`.
struct AgentGuideCard: View {
    let state: SessionsState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The width of the card.
    static let width: CGFloat = 360
    /// The room at the right of the card. The stage keeps its own padding at the left.
    static let gap: CGFloat = 16
    /// What the card takes from the stage.
    static let columnWidth: CGFloat = width + gap

    private var demo: DemoCenter { state.demo }

    var body: some View {
        // The stall hint counts seconds, so the card reads the clock every 5 s.
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let guide = demo.guide(state.agentsModel, now: context.date)
            let step = demo.shownStep(guide)
            VStack(alignment: .leading, spacing: 0) {
                header(guide, step)
                Rectangle().fill(Palette.hairline).frame(height: 1)
                // The card is as tall as its step. When the room is short, only the middle scrolls:
                // the buttons stay at the bottom, and a soft edge shows that there is more.
                ViewThatFits(in: .vertical) {
                    content(guide, step, .all)
                    VStack(spacing: 0) {
                        ScrollView { content(guide, step, .body) }
                            .scrollIndicators(.automatic)
                            .overlay(alignment: .bottom) { ScrollEdge() }
                        content(guide, step, .footer)
                    }
                }
            }
            .frame(width: Self.width)
            .floating(radius: 14, shadow: 0.12, blur: 16)
            .animation(BrandTokens.stepChange(reduceMotion: reduceMotion), value: step)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Agent guide, step \(guide.card(step).number) of 4")
        }
        .onAppear {
            state.agentsModel.refresh()
            demo.startWatching()
        }
    }

    private func header(_ guide: AgentGuide, _ step: AgentGuide.Step) -> some View {
        HStack(spacing: 10) {
            AnnotateMark(lineWidth: 2.4).frame(width: 18, height: 18).accessibilityHidden(true)
            Text("Agent guide").font(BrandTokens.hand(16)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            Spacer()
            StepDots(guide: guide, shown: step) { s in demo.viewing = s }
            IconButton(symbol: "xmark", help: "Close the guide. “Agent guide” opens it again.") { demo.showGuide = false }
        }
        .padding(.horizontal, 14).frame(height: 44)
    }

    private func content(_ guide: AgentGuide, _ step: AgentGuide.Step, _ part: GuideStepView.Part) -> some View {
        GuideStepView(state: state, guide: guide, step: step, part: part)
            .id(step)
            .transition(.opacity)
    }
}

/// One step of the guide: its title and words, what belongs to it, the hint and the buttons.
/// Small parts, so that each one type-checks fast.
struct GuideStepView: View {
    /// The whole step, the part that scrolls, or the buttons that stay at the bottom.
    enum Part { case all, body, footer }

    let state: SessionsState
    let guide: AgentGuide
    let step: AgentGuide.Step
    var part: Part = .all

    private var demo: DemoCenter { state.demo }
    private var card: AgentGuide.Card { guide.card(step) }
    private var finished: Bool { guide.finish != nil && step == .watch }

    var body: some View {
        switch part {
        case .all:
            VStack(alignment: .leading, spacing: 12) {
                top
                middle
                hint
                if !finished { GuideButtons(state: state, step: step, actions: buttons) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        case .body:
            VStack(alignment: .leading, spacing: 12) {
                top
                middle
                hint
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        case .footer:
            if !finished {
                GuideButtons(state: state, step: step, actions: buttons)
                    .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// The connect step draws its own rows, so its Connect buttons are left out here.
    private var buttons: [AgentGuide.Action] {
        step == .connect ? card.actions.filter { $0.id != .connect } : card.actions
    }

    @ViewBuilder private var top: some View {
        if let finish = guide.finish, step == .watch {
            Celebration(state: state, title: finish.title, text: finish.body, actions: finish.actions)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StepNumber(number: card.number, done: card.state == .done)
                Text(card.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.text)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(card.body).font(.system(size: 13)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var middle: some View {
        switch step {
        case .look: look
        case .connect: AgentList(model: state.agentsModel, compact: true)
        case .ask: ask
        case .watch: watch
        }
    }

    @ViewBuilder private var look: some View {
        if !demo.momentClicked {
            Label("Click a numbered dot on the timeline, or a card in Moments.", systemImage: "hand.point.up.left")
                .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.text)
        }
    }

    @ViewBuilder private var ask: some View {
        PromptBox()
        if demo.running != nil, let line = demo.activityLine { LiveLine(text: line) }
    }

    private var liveText: String? {
        if guide.isComplete { return nil }
        if let line = demo.activityLine { return line }
        guard let agent = demo.running else { return nil }
        return agent.label + " \u{B7} starting\u{2026}"
    }

    @ViewBuilder private var watch: some View {
        if let text = liveText { LiveLine(text: text) }
        ChecksList(guide: guide)
        ExpectedAnswerCard(guide: guide)
    }

    @ViewBuilder private var hint: some View {
        if step == .ask || step == .watch, let text = guide.stallHint {
            Label(text, systemImage: "lightbulb")
                .font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.raised))
        }
    }
}

/// A soft edge at the bottom of a list that scrolls, so a cut row reads as "there is more".
private struct ScrollEdge: View {
    var body: some View {
        LinearGradient(colors: [Palette.surface.opacity(0), Palette.surface], startPoint: .top, endPoint: .bottom)
            .frame(height: 28)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Gives its one view the height that the view wants, up to `cap`. A view that wants more gets
/// `cap`, and scrolls in it. Unlike a frame with a maximum, the area is never taller than the view.
struct CappedHeight: Layout {
    var cap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let height = min(ideal.height, cap, proposal.height ?? .infinity)
        return CGSize(width: proposal.width ?? ideal.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

private struct StepNumber: View {
    let number: Int
    let done: Bool

    var body: some View {
        Text("\(number)").font(.system(size: 12, weight: .bold).monospacedDigit()).foregroundStyle(BrandTokens.onCoral)
            .frame(width: 20, height: 20).background(Circle().fill(done ? Palette.others : Palette.coral))
            .accessibilityHidden(true)
    }
}

/// The buttons of a card, the main one coral. The model names them; this view does the work.
struct GuideButtons: View {
    let state: SessionsState
    let step: AgentGuide.Step
    let actions: [AgentGuide.Action]
    @State private var copied: AgentGuide.ActionID?

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(actions, id: \.self) { action in
                let title = copied == action.id ? "Copied" : action.title
                if action.primary {
                    Button(title) { perform(action) }.buttonStyle(CoralButton()).disabled(disabled(action))
                } else if action.id == .skip {
                    Button(title) { perform(action) }.buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.textSecondary).frame(height: 30)
                } else {
                    Button(title) { perform(action) }.buttonStyle(QuietButton()).disabled(disabled(action))
                }
            }
        }
    }

    private func disabled(_ action: AgentGuide.Action) -> Bool {
        action.id == .runForMe && !state.demo.canRun
    }

    private func perform(_ action: AgentGuide.Action) {
        state.performGuide(action, step: step)
        if action.id == .copyPrompt || action.id == .copyConfig {
            copied = action.id
            Task { try? await Task.sleep(for: .seconds(1.4)); copied = nil }
        }
    }
}

/// The prompt, ready to read and to select.
struct PromptBox: View {
    var body: some View {
        Text(DemoMeeting.prompt).font(.system(size: 12.5)).foregroundStyle(Palette.text).lineSpacing(2)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.field))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline))
    }
}

/// "Claude Code · reading moment 3…"
struct LiveLine: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Four dots: a dot is on when its step is done or skipped; the one on show is wide. Each is a button.
struct StepDots: View {
    let guide: AgentGuide
    let shown: AgentGuide.Step
    let go: (AgentGuide.Step) -> Void

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(AgentGuide.Step.allCases.enumerated()), id: \.offset) { i, s in
                StepDot(number: i + 1, title: guide.card(s).title, state: guide.state(of: s), on: guide.dots[i], shown: s == shown) { go(s) }
            }
        }
    }
}

private struct StepDot: View {
    let number: Int
    let title: String
    let state: AgentGuide.State
    let on: Bool
    let shown: Bool
    let action: () -> Void

    private var colour: Color { shown || on ? Palette.coral : Palette.stroke }
    private var width: CGFloat { shown ? 18 : 7 }
    private var opacity: Double { on && !shown ? 0.55 : 1 }

    var body: some View {
        Button(action: action) {
            Capsule().fill(colour).frame(width: width, height: 7).opacity(opacity)
                .frame(height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Step \(number): \(title)")
        .accessibilityLabel("Step \(number), \(title), \(state.rawValue)")
    }
}

/// The five checks. A check that is not true yet waits; it never turns red.
struct ChecksList: View {
    let guide: AgentGuide

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(guide.checksLine).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textTertiary)
            ForEach(guide.checks) { row in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 9) {
                        Image(systemName: row.done ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(row.done ? Palette.others : Palette.textTertiary)
                            .contentTransition(.symbolEffect(.replace))
                        Text(row.title).font(.system(size: 13, weight: row.done ? .semibold : .regular))
                            .foregroundStyle(row.done ? Palette.text : Palette.textSecondary)
                    }
                    if let hint = row.hint {
                        Text(hint).font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary).padding(.leading, 24)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(row.title), \(row.done ? "done" : "waiting")")
            }
        }
    }
}

/// "Your agent should say something like this", with the expected answer.
struct ExpectedAnswerCard: View {
    let guide: AgentGuide
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
                    Text(guide.expectedTitle).font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                }
                .foregroundStyle(Palette.text).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Open" : "Closed")
            if open {
                Text(guide.expectedAnswer).font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).lineSpacing(2)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text(guide.expectedCaption).font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline))
    }
}

/// The end of the demo: the mark draws itself (600 ms, none with Reduce Motion) and two next steps.
struct Celebration: View {
    let state: SessionsState
    let title: String
    let text: String
    let actions: [AgentGuide.Action]
    @State private var drawn: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                MarkStroke().trim(from: 0, to: drawn)
                    .stroke(LinearGradient(gradient: AnnotateMark.gradient, startPoint: .leading, endPoint: .trailing),
                            style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    .frame(width: 40, height: 40)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            }
            Text(text).font(.system(size: 13)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            GuideButtons(state: state, step: .watch, actions: actions)
        }
        .onAppear {
            if reduceMotion { drawn = 1 } else { withAnimation(.easeOut(duration: 0.6)) { drawn = 1 } }
        }
    }
}

/// The path of the Annotate mark, as a shape that can be drawn bit by bit.
struct MarkStroke: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + r.width * 0.16, y: r.minY + r.height * 0.82))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.5, y: r.minY + r.height * 0.18))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.84, y: r.minY + r.height * 0.82))
        return p
    }
}

/// The first view of a new library: record, or try the agent demo.
struct WelcomeCards: View {
    let state: SessionsState

    var body: some View {
        VStack(spacing: 22) {
            AnnotateMark(lineWidth: 9).frame(width: 76, height: 76)
            VStack(spacing: 6) {
                Text("Welcome to Annotate").font(BrandTokens.title).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
                Text("Annotate keeps the screen, the words and what you draw, all in one place.")
                    .font(BrandTokens.body).foregroundStyle(Palette.textSecondary)
            }
            HStack(alignment: .top, spacing: 14) {
                card(symbol: "record.circle", title: "Record a meeting", detail: "Draw on your screen while you talk. Each drawing becomes a moment.",
                     button: "Start recording", coral: false) { state.perform(.record) }
                let entry = AgentGuide.entry(.emptyLibrary, demoAdded: state.demo.exists, agentConnected: state.agentsModel.anyConnected)
                card(symbol: "play.circle", title: entry.title, detail: entry.body ?? "",
                     button: state.demo.adding ? "Adding…" : entry.action.title, coral: true) { state.startDemo() }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 620)
            Button("Show me around") { state.perform(.guide) }.buttonStyle(.plain)
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 32).padding(.bottom, 60)
        .onAppear { DemoCenter.prepare() }
    }

    private func card(symbol: String, title: String, detail: String, button: String, coral: Bool,
                      action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 22, weight: .medium)).foregroundStyle(coral ? Palette.coralText : Palette.text)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
            Text(detail).font(.system(size: 13)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if coral {
                Button(button, action: action).buttonStyle(CoralButton(size: .large)).disabled(state.demo.adding)
            } else {
                Button(button, action: action).buttonStyle(QuietButton(size: .large))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(coral ? Palette.coral.opacity(0.55) : Palette.hairline, lineWidth: coral ? 1.5 : 1))
        .accessibilityElement(children: .contain)
    }
}

/// "Demo", on the demo everywhere it shows.
struct DemoChip: View {
    var body: some View {
        Text("Demo").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Palette.coralText)
            .padding(.horizontal, 7).frame(height: 18)
            .background(Capsule().fill(Palette.selection))
            .accessibilityLabel("Demo session")
    }
}

/// The last onboarding step: "Meet your agent". Optional: "Start annotating" ends onboarding as before.
struct AgentDemoStep: View {
    let model: OnboardingModel

    private var entry: (title: String, body: String?, action: AgentGuide.Action, showsDot: Bool) {
        AgentGuide.entry(.onboarding, demoAdded: false, agentConnected: false)
    }

    var body: some View {
        StepLayout(title: model.step.title, text: entry.body ?? "", model: model) {
            ZStack {
                BrandTokens.ground
                // The four steps as tiles over the width of the picture. In a picture too low for
                // them, the short list.
                ViewThatFits(in: .vertical) {
                    tiles
                    list
                }
                .accessibilityElement(children: .combine)
            }
        } buttons: {
            Button("Start annotating") { model.finish() }.buttonStyle(.plain)
                .font(.system(size: 13, weight: .medium)).foregroundStyle(BrandTokens.textSecondary)
            Button(entry.action.title) {
                model.finish()
                AgentDemoLaunch.open()
            }
            .buttonStyle(CoralButtonStyle()).keyboardShortcut(.defaultAction)
        }
    }
}

extension AgentDemoStep {
    private static let guide = AgentGuide(AgentGuide.Input(demoAdded: true))

    static func title(_ step: AgentGuide.Step) -> String { guide.card(step).title }

    /// What each step of the demo is, in one line of the picture.
    static func detail(_ step: AgentGuide.Step) -> String {
        switch step {
        case .look: return "A short, made-up meeting with four moments of ink."
        case .connect: return "Claude Code, Codex, Cursor or another agent that you use."
        case .ask: return "Annotate gives you the words to paste."
        case .watch: return "Five checks turn on while it reads and fixes."
        }
    }

    private func badge(_ number: Int) -> some View {
        Text("\(number)").font(.system(size: 12, weight: .bold)).foregroundStyle(BrandTokens.onCoral)
            .frame(width: 22, height: 22).background(Circle().fill(BrandTokens.coral))
    }

    private var tiles: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(Array(AgentGuide.Step.allCases.enumerated()), id: \.offset) { i, step in
                VStack(alignment: .leading, spacing: 8) {
                    badge(i + 1)
                    Text(Self.title(step)).font(.system(size: 14, weight: .semibold)).foregroundStyle(BrandTokens.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(Self.detail(step)).font(.system(size: 12.5)).foregroundStyle(BrandTokens.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(BrandTokens.raised))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(BrandTokens.hairline))
                .place("agent tile \(i + 1)")
            }
        }
        // As high as the highest tile, so that the four tiles are one row of one height.
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 880)
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(AgentGuide.Step.allCases.enumerated()), id: \.offset) { i, step in
                HStack(spacing: 10) {
                    badge(i + 1)
                    Text(Self.title(step)).font(.system(size: 14, weight: .medium)).foregroundStyle(BrandTokens.text)
                }
            }
        }
    }
}

/// Opens the window and the demo, from a place outside the window, such as onboarding.
@MainActor
enum AgentDemoLaunch {
    static func open() {
        SessionsWindow.show(root: MainMenu.shared.sessionsRoot?() ?? SettingsStore.shared.settings.sessionsRootURL)
        // The demo has a guide of its own. The guide of the window waits.
        SessionsWindow.shared?.state.guide = nil
        SessionsWindow.shared?.state.endInkTour()
        SessionsWindow.shared?.state.startDemo()
    }
}

/// In the review header: "Claude Code is working…" while an agent writes, and on the demo its chip
/// and "Agent guide", which opens the guide again.
struct AgentHeaderItems: View {
    let model: ReviewModel
    let state: SessionsState

    var body: some View {
        HStack(spacing: 8) {
            if let who = model.work.working {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("\(who) is working…").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
            if model.entry.isDemo == true {
                DemoChip()
                if !state.demo.showGuide {
                    Button { state.demo.showGuide = true } label: { Label("Agent guide", systemImage: "book") }
                        .buttonStyle(QuietButton())
                }
            }
        }
        // Pages stay built while hidden: the watch runs only while the page shows.
        .whileShown { model.work.watch() }
        .onPageHide { model.work.stop() }
    }
}
