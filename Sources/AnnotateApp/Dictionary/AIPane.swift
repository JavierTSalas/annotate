import AnnotateCore
import SwiftUI

/// Settings › Smart search: who writes the names, summaries and keywords, and the AI provider.
///
/// On this Mac is the default. The four providers stand side by side in one list, in the same
/// words, and none is chosen for the person. A provider that sends text off this Mac is used
/// only after the sheet with the facts and its yes. "Test" sends one fixed sentence and no
/// text of a session.
struct AIPane: View {
    let store: SettingsStore
    var state: SessionsState?
    @State private var found: Set<AIProviderID> = []
    @State private var looked = false

    var body: some View {
        Form {
            SmartSearchModeSection(store: store, state: state)
            Section {
                ForEach(AIProviderID.allCases, id: \.self) { (id: AIProviderID) in
                    ProviderChoiceRow(id: id, store: store, found: found.contains(id), looked: looked)
                }
            } header: {
                Text("AI provider")
            } footer: {
                Text("Annotate picks none for you. Picking one sends nothing: text goes out only after you turn it on and say yes.")
            }
            if let id = store.settings.aiProvider {
                ProviderDetailSection(id: id, store: store)
            }
            ConsentSection(store: store, state: state)
        }
        .whileShown {
            // Only when the person opens the page: the pages of the window stay built while hidden.
            // Looking for the agents reads a few folders. Off the main thread, so the page opens at once.
            let agents: [LocalAgent] = await Task.detached(priority: .utility) { AIProviders.installedAgents() }.value
            found = Set(agents.map { $0 == .claudeCode ? AIProviderID.claudeCode : AIProviderID.codex })
            looked = true
        }
    }
}

/// Off, on this Mac, or with the provider.
private struct SmartSearchModeSection: View {
    let store: SettingsStore
    var state: SessionsState?

    var body: some View {
        Section {
            ChoiceRow("Write with", selection: writer) {
                Text(InsightsModel.device.label).tag(InsightsModel.device)
                Text(providerLabel).tag(InsightsModel.provider)
                Text(InsightsModel.off.label).tag(InsightsModel.off)
            }
        } header: {
            Text("Names and summaries")
        } footer: {
            Text(note)
        }
    }

    private var providerLabel: String {
        store.settings.aiProvider.map { "With \($0.label)" } ?? InsightsModel.provider.label
    }

    private var writer: Binding<InsightsModel> {
        Binding(get: { store.settings.sessionInsightsModel }, set: { (m: InsightsModel) in choose(m) })
    }

    /// Every change goes through the one gate. Without the window, a provider that leaves the
    /// Mac cannot ask, so nothing changes.
    private func choose(_ m: InsightsModel) {
        if let state { state.chooseWriter(m); return }
        store.update { _ = $0.chooseSmartSearch(m) }
    }

    private var note: String {
        let s = store.settings
        switch s.sessionInsightsModel {
        case .off: return "Sessions keep the name that you give them. Search still finds every word."
        case .device: return "The model of macOS writes a name, a summary and keywords for each session. Nothing leaves this Mac."
        case .provider:
            guard let p = s.makeAIProvider() else { return "Pick a provider below." }
            return p.privacyLine
        }
    }
}

/// One provider in the list: its name, one line, and whether it is on this Mac.
private struct ProviderChoiceRow: View {
    let id: AIProviderID
    let store: SettingsStore
    let found: Bool
    let looked: Bool

    private var chosen: Bool { store.settings.aiProvider == id }

    var body: some View {
        LabeledContent {
            if chosen {
                StateLabel(text: "Chosen", good: true)
            } else {
                Button("Use") { store.update { $0.setAIProvider(id) } }
                    .accessibilityLabel("Use \(id.label)")
            }
        } label: {
            Text(id.label)
            Text(id.summary + " · " + where_)
        }
    }

    private var where_: String {
        if id.agent == nil { return id.takesKey ? "needs a key or a local URL" : "ready" }
        if !looked { return "looking…" }
        return found ? "found on this Mac" : "not on this Mac"
    }
}

/// The model, the endpoint, the key and "Test" of the chosen provider.
private struct ProviderDetailSection: View {
    let id: AIProviderID
    let store: SettingsStore
    @Environment(\.pagePlace) private var page
    @State private var model = ""
    @State private var endpoint = ""
    @State private var key = ""
    @State private var hasKey = false
    @State private var keyNote: String?
    @State private var test: String?
    @State private var testing: Task<Void, Never>?

    var body: some View {
        Section {
            LabeledContent {
                TextField("Model", text: $model, prompt: Text(id.defaultModel ?? "model name"))
                    .textFieldStyle(.roundedBorder).frame(width: 230)
                    .onSubmit(saveModel)
                    .accessibilityLabel("Model of \(id.label)")
            } label: {
                Text("Model")
                Text(id.modelHint)
            }
            if id == .openAICompatible {
                LabeledContent {
                    TextField("URL", text: $endpoint, prompt: Text("http://localhost:11434/v1"))
                        .textFieldStyle(.roundedBorder).frame(width: 230)
                        .onSubmit(saveModel)
                        .accessibilityLabel("Endpoint URL")
                } label: {
                    Text("Endpoint")
                    Text(endpointNote)
                }
            }
            if id.takesKey { keyRow }
            testRow
        } header: {
            Text(id.label)
        } footer: {
            Text(privacy)
        }
        // The page stays built while hidden: it asks the Keychain only when it shows, and a hidden page stops its test.
        .whileShown { await load() }
        .onChange(of: id) { _, _ in if page?.isShown ?? true { Task { await load() } } }
        .onPageHide { testing?.cancel() }
    }

    private var keyRow: some View {
        LabeledContent {
            HStack(spacing: 8) {
                SecureField("Key", text: $key, prompt: Text(hasKey ? "A key is saved" : "Paste the key"))
                    .textFieldStyle(.roundedBorder).frame(width: 170)
                    .accessibilityLabel("Key of \(id.label)")
                Button("Save") { saveKey() }.disabled(key.isEmpty)
            }
        } label: {
            Text("Key")
            Text(keyNote ?? (hasKey ? "Saved in your Keychain. Annotate never shows it." : "Kept in your Keychain, never in a file."))
        }
    }

    private var testRow: some View {
        LabeledContent {
            HStack(spacing: 10) {
                if testing != nil { ProgressView().controlSize(.small) }
                Button(testing == nil ? "Test" : "Stop") {
                    if testing == nil { runTest() } else { stopTest() }
                }
                    .help("Sends one fixed sentence, and no text of a session, to \(destination).")
            }
        } label: {
            Text("Check the connection")
            Text(test ?? "Sends one fixed sentence to \(destination). No text of a session.")
        }
    }

    private var provider: (any AIProvider)? { store.settings.makeAIProvider(key: AIKeyStore.reader(for: id)) }
    private var destination: String { provider?.destination ?? id.label }
    private var privacy: String { provider?.privacyLine ?? "Add the URL of the endpoint." }

    private var endpointNote: String {
        guard !endpoint.isEmpty else { return "On this Mac (localhost), nothing leaves it." }
        guard let url = AIEndpoint.parse(endpoint) else { return "Use an http or https URL." }
        let host = url.host?.lowercased() ?? ""
        return ["localhost", "127.0.0.1", "::1"].contains(host) ? "On this Mac: nothing leaves it." : "Text goes to \(host)."
    }

    private func load() async {
        model = store.settings.aiModel ?? ""
        endpoint = store.settings.aiEndpoint ?? ""
        test = nil
        key = ""
        keyNote = nil
        let id = self.id
        if id.takesKey {
            hasKey = await Task.detached(priority: .utility) { AIKeyStore.store.has(id) }.value
        } else {
            hasKey = false
        }
    }

    private func saveModel() {
        let e = id == .openAICompatible ? endpoint : nil
        if let e, !e.isEmpty, AIEndpoint.parse(e) == nil { return }
        store.update { $0.setAIProvider(id, model: model, endpoint: e) }
    }

    private func saveKey() {
        do {
            try AIKeyStore.store.save(key, for: id)
            hasKey = true
            keyNote = "Saved in your Keychain."
        } catch {
            keyNote = "\(error)"
        }
        key = ""
    }

    /// The click on "Test", beside the name of the destination, is the yes for one fixed sentence.
    private func runTest() {
        saveModel()
        guard let p = provider else { test = "Add the URL of the endpoint first."; return }
        test = "Testing…"
        let name = store.settings.aiModel
        testing = Task {
            let report = await AISelfTest.run(provider: p, model: name)
            guard !Task.isCancelled else { return }
            test = report.line
            testing = nil
        }
    }

    private func stopTest() {
        testing?.cancel()
        testing = nil
        test = "The test was stopped."
    }
}

/// The yes of the person: what it covers, and a way to take it back.
private struct ConsentSection: View {
    let store: SettingsStore
    var state: SessionsState?

    var body: some View {
        if let line {
            Section {
                LabeledContent {
                    if store.settings.aiConsent != nil {
                        Button("Take back") { store.update { $0.aiConsent = nil } }
                            .help("Smart search stops sending at once. Sessions stay as they are.")
                    } else if let state, let ask = state.insights.consentRequest() {
                        Button("Review…") { state.consent = ask }
                    }
                } label: {
                    Text("Your yes")
                    Text(line)
                }
            }
        }
    }

    private var line: String? {
        let s = store.settings
        if let yes = s.aiConsent {
            let when: String = yes.at.date.formatted(date: .abbreviated, time: .shortened)
            let what: String = yes.scope == .allSessions ? "all sessions" : "sessions after that"
            return "Text goes to \(yes.destination). You said yes on \(when), for \(what)."
        }
        return s.smartSearchWaitsForYes ? "Smart search waits for your yes. Nothing was sent." : nil
    }
}
