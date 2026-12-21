import AnnotateCore
import SwiftUI

/// The onboarding step "Make it searchable".
///
/// Smart search is already on, with the model of this Mac. The step shows that choice first,
/// then the four providers side by side in the same words. A provider that sends text off this
/// Mac shows what goes, where it goes and what never goes before its button: that button is the
/// yes, for new sessions only. "Not now" keeps it on this Mac. Nothing here sends a word.
struct SearchableStep: View {
    let model: OnboardingModel
    @State private var choice: AIProviderID?
    @State private var found: Set<AIProviderID> = []
    @State private var looked = false

    /// `choice` and `found` are for the snapshots: a test shows a pick without a click.
    init(model: OnboardingModel, choice: AIProviderID? = nil, found: Set<AIProviderID> = []) {
        self.model = model
        _choice = State(initialValue: choice)
        _found = State(initialValue: found)
        _looked = State(initialValue: !found.isEmpty)
    }

    var body: some View {
        StepLayout(title: model.step.title, text: SearchableCopy.text, note: note,
                   noteTone: SearchableCopy.tone(choice, found: ready || !looked), model: model) {
            SearchablePicture(choice: $choice, found: found, looked: looked)
        } buttons: {
            SearchableButtons(model: model, choice: choice, ready: ready)
        }
        .task {
            if choice == nil, model.store.settings.sessionInsightsModel == .provider { choice = model.store.settings.aiProvider }
            let agents: [LocalAgent] = await Task.detached(priority: .utility) { AIProviders.installedAgents() }.value
            found = Set(agents.map { $0 == .claudeCode ? AIProviderID.claudeCode : AIProviderID.codex })
            looked = true
        }
    }

    /// False for an agent that is not on this Mac.
    private var ready: Bool { choice.map { $0.agent == nil || found.contains($0) } ?? true }

    private var note: String { SearchableCopy.note(choice, found: ready || !looked) }
}

/// The words of the step, apart from the view, so that a test can read them.
enum SearchableCopy {
    static let text = "Annotate writes a name, a summary and keywords for each session, so you find it again by what was said."

    /// What the choice does. For a provider that leaves this Mac: what goes, where, and what never goes.
    static func note(_ choice: AIProviderID?, found: Bool) -> String {
        guard let id = choice else { return "On now, with the model of this Mac. Nothing leaves it." }
        if id.agent != nil, !found { return "\(id.label) is not on this Mac. Install it, or keep this on this Mac." }
        if id.takesKey { return "\(id.label) needs a key or a URL: finish in Settings › Smart search. Nothing is sent before you turn it on there." }
        let to = id == .claudeCode ? "Anthropic" : "OpenAI"
        return "This sends text off your Mac: the words, names, window titles and screen text of new sessions go to \(to) through \(id.label). Never audio, video or screenshots."
    }

    /// Coral only when the choice cannot work: the agent is not on this Mac.
    static func tone(_ choice: AIProviderID?, found: Bool) -> StepNoteTone {
        if let id = choice, id.agent != nil, !found { return .fault }
        return .plain
    }

    static func button(_ choice: AIProviderID?) -> String {
        guard let id = choice else { return "Keep it on this Mac" }
        return id.takesKey ? "Use \(id.label) Later" : "Send to \(id.label) and Turn On"
    }
}

/// On this Mac at the top, the providers below it in a grid of equals.
private struct SearchablePicture: View {
    @Binding var choice: AIProviderID?
    let found: Set<AIProviderID>
    let looked: Bool

    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        ZStack {
            BrandTokens.ground
            // The picture of the step on top when the room allows: words go in, a search finds one.
            ViewThatFits(in: .vertical) {
                VStack(spacing: 10) {
                    IntakeAnimation().frame(height: 56)
                    options
                }
                options
            }
            .padding(14)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Who writes for smart search")
    }

    private var options: some View {
        VStack(spacing: 8) {
            SearchableOption(title: InsightsModel.device.label, detail: "The default. Nothing leaves this Mac.", symbol: "lock",
                             selected: choice == nil) { choice = nil }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(AIProviderID.allCases, id: \.self) { (id: AIProviderID) in
                    SearchableOption(title: id.label, detail: state(id), symbol: id.agent == nil ? "network" : "terminal",
                                     selected: choice == id) { choice = id }
                }
            }
        }
    }

    private func state(_ id: AIProviderID) -> String {
        if id.agent == nil { return id == .openRouter ? "With your key" : "Ollama, LM Studio…" }
        if !looked { return "Looking…" }
        return found.contains(id) ? "Found on this Mac" : "Not on this Mac"
    }
}

private struct SearchableOption: View {
    let title: String
    let detail: String
    let symbol: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(selected ? BrandTokens.coral : BrandTokens.textTertiary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(BrandTokens.text)
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(BrandTokens.textSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(BrandTokens.raised))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? BrandTokens.coral : BrandTokens.hairline, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title + ", " + detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SearchableButtons: View {
    let model: OnboardingModel
    let choice: AIProviderID?
    let ready: Bool

    var body: some View {
        Button("Not now") { keepOnThisMac() }.buttonStyle(QuietButtonStyle())
        if choice == nil {
            Button(SearchableCopy.button(nil)) { keepOnThisMac() }
                .buttonStyle(CoralButtonStyle()).keyboardShortcut(.defaultAction)
        } else {
            // No default key: text goes out only on a click of this button, with the facts above it.
            Button(SearchableCopy.button(choice)) { turnOn() }
                .buttonStyle(CoralButtonStyle())
                .disabled(!ready)
        }
    }

    private func keepOnThisMac() {
        model.store.update { _ = $0.chooseInOnboarding(nil, agreed: false) }
        model.next()
    }

    private func turnOn() {
        model.store.update { _ = $0.chooseInOnboarding(choice, agreed: true) }
        model.next()
    }
}
