import AnnotateCore
import AppKit
import Observation
import SwiftUI

/// The agents on this Mac and their connection to Annotate: Settings › Agents and step 2 of
/// the agent guide. Nothing is written to an agent config before the person confirms the
/// change that the row shows.
@MainActor
@Observable
final class AgentsModel {
    struct Row: Equatable, Identifiable {
        var client: AgentClient
        var state: AgentConnectionState
        var id: String { client.id }
    }

    private(set) var rows: [Row] = AgentClient.allCases.map { Row(client: $0, state: .notInstalled) }
    /// The tool count of the last handshake, for each agent.
    private(set) var tools: [AgentClient: Int] = [:]
    private(set) var busy: AgentClient?
    private(set) var failures: [AgentClient: String] = [:]
    /// The change that waits for the second click, with what it will do.
    var pending: AgentConfigChange?
    /// Connect with `--read-only`: the agent can read but not write work.
    var readOnly = false
    private(set) var loaded = false
    /// Called with "any agent connected" after each read.
    @ObservationIgnored var onChange: (Bool) -> Void = { _ in }

    @ObservationIgnored let connector: AgentConnector

    /// Runs the command of a change, such as `claude mcp add`. The same shape as the `run` of `AgentConnector.apply`.
    typealias Runner = @Sendable (URL, [String]) throws -> (status: Int32, output: String)
    /// Starts the server as the agent will and counts its tools.
    typealias Handshake = @Sendable (URL, [String]) throws -> Int

    @ObservationIgnored let run: Runner
    @ObservationIgnored let handshake: Handshake

    init(connector: AgentConnector = AgentsModel.defaultConnector(),
         run: @escaping Runner = AgentsModel.defaultRunner(),
         handshake: @escaping Handshake = AgentsModel.defaultHandshake()) {
        self.connector = connector
        self.run = run
        self.handshake = handshake
    }

    /// True in a test run.
    private static var testing: Bool { NSClassFromString("XCTestCase") != nil }

    /// The real runner starts the command. A test run gets one that starts nothing:
    /// a test that wants a command to run gives its own.
    static func defaultRunner() -> Runner {
        guard !testing else { return { _, _ in (status: 1, output: "No command runs in a test.") } }
        return AgentConnector.runProcess
    }

    /// The real handshake starts the server. A test run gets one that starts nothing.
    static func defaultHandshake() -> Handshake {
        guard !testing else { return { _, _ in throw AgentConnector.Failure.handshake("No handshake in a test.") } }
        return { try AgentConnector.handshake(command: $0, arguments: $1) }
    }

    /// One model for a settings pane that has no window state, for example in a snapshot.
    static let standalone = AgentsModel()

    /// `ANNOTATE_AGENT_HOME` puts every agent config under another folder. Tests set it, so
    /// they never read or write the agent configs of the person.
    static func defaultConnector(env: [String: String] = ProcessInfo.processInfo.environment) -> AgentConnector {
        var home = env["ANNOTATE_AGENT_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        // A test run never reads the agent configs of the person, also when it forgot the variable.
        if home == nil, NSClassFromString("XCTestCase") != nil {
            home = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-agent-home-\(ProcessInfo.processInfo.processIdentifier)")
        }
        if let home {
            // The tool is a path in the test home too: a handshake never starts the installed app.
            let tool = env["ANNOTATE_AGENT_TOOL"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent("annotate-test-tool")
            return AgentConnector(tool: tool, home: home, applications: [home.appendingPathComponent("Applications")], env: ["PATH": ""])
        }
        return AgentConnector(tool: AgentConnection.tool, env: env)
    }

    var anyConnected: Bool { rows.contains { $0.state.isConnected } }
    var connected: [AgentClient] { rows.filter { $0.state.isConnected }.map(\.client) }

    /// The command line agents that "Run it for me" can start: installed is enough, the run brings its own server.
    private(set) var runnable: [LocalAgent] = []

    func state(_ client: AgentClient) -> AgentConnectionState { rows.first { $0.client == client }?.state ?? .notInstalled }

    /// What a read of the configs gives. A test replaces it to make a read slow.
    typealias Reader = @Sendable (AgentConnector) -> (rows: [Row], runnable: [LocalAgent])
    @ObservationIgnored var read: Reader = { connector in
        (AgentClient.allCases.map { Row(client: $0, state: connector.state($0)) },
         AgentClient.allCases.filter { connector.executable($0) != nil }.compactMap(\.localAgent))
    }
    /// The number of the last read. An older one that comes back late is thrown away.
    @ObservationIgnored private var lastRead = 0

    /// Reads the configs again. It only reads.
    func refresh() {
        let connector = self.connector, read = self.read
        lastRead += 1
        let number = lastRead
        Task {
            let (fresh, run) = await Task.detached(priority: .userInitiated) { read(connector) }.value
            guard number == lastRead else { return }
            if fresh != rows { rows = fresh }
            if run != runnable { runnable = run }
            loaded = true
            onChange(anyConnected)
        }
    }

    /// The first click: shows what Connect will change.
    func askConnect(_ client: AgentClient) {
        failures[client] = nil
        pending = connector.connectChange(client, readOnly: readOnly)
    }

    func askDisconnect(_ client: AgentClient) {
        failures[client] = nil
        pending = connector.disconnectChange(client)
    }

    func cancel() { pending = nil }

    /// The second click: makes the change, then checks it with a handshake.
    func confirm() {
        guard let change = pending else { return }
        pending = nil
        busy = change.client
        let connector = self.connector, readOnly = self.readOnly, run = self.run, handshake = self.handshake
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (AgentConnectionState, Int?, String?) in
                do {
                    try connector.apply(change, readOnly: readOnly, run: run)
                } catch {
                    return (connector.state(change.client), nil, (error as? AgentConnector.Failure)?.description ?? error.localizedDescription)
                }
                let state = connector.state(change.client)
                guard change.connect else { return (state, nil, nil) }
                // The server answers as it will for the agent: the same binary, the same arguments.
                let count = try? handshake(connector.tool, AgentConnector.arguments(readOnly: readOnly))
                return (state, count, nil)
            }.value
            busy = nil
            if let i = rows.firstIndex(where: { $0.client == change.client }) { rows[i].state = result.0 }
            tools[change.client] = result.1
            if let failure = result.2 { failures[change.client] = failure }
            onChange(anyConnected)
            // A read that began before the change would put the old state back. This one takes its place.
            refresh()
        }
    }

    func snippet(_ client: AgentClient?) -> String { connector.snippet(client, readOnly: readOnly) }
}

// MARK: Views

/// Settings › Agents: one row for each agent, the demo, and the config for any other agent.
struct AgentsPane: View {
    let store: SettingsStore
    var state: SessionsState?

    private var model: AgentsModel { state?.agentsModel ?? AgentsModel.standalone }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let state { DemoCallout(state: state) }
            AgentList(model: model)
            OtherAgentCard(model: model)
            Text("Annotate writes to an agent config only when you press Connect, and Disconnect removes exactly that entry.")
                .font(.system(size: 12)).foregroundStyle(Palette.textTertiary).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { model.refresh() }
    }
}

/// "Try the agent demo" as a card in Settings › Agents.
struct DemoCallout: View {
    let state: SessionsState

    private var demo: DemoCenter { state.demo }
    private var entry: (title: String, body: String?, action: AgentGuide.Action, showsDot: Bool) {
        AgentGuide.entry(.settings, demoAdded: demo.exists, agentConnected: state.agentsModel.anyConnected)
    }

    var body: some View {
        Card {
            HStack(spacing: 14) {
                Image(systemName: "play.circle").font(.system(size: 20, weight: .medium)).foregroundStyle(Palette.coralText).frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                    Text(entry.body ?? "")
                        .font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(entry.action.title) { state.startDemo() }.buttonStyle(CoralButton())
            }
        }
        .onAppear { DemoCenter.prepare() }
    }
}

/// The agents, each with one button. A click shows the change first; the second click makes it.
struct AgentList: View {
    let model: AgentsModel
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(visibleRows) { row in AgentRow(model: model, row: row, compact: compact) }
            if !compact {
                // A card like the rows above, so its switch stands in the line of their buttons.
                Card(padding: AgentRow.padding) {
                    Toggle(isOn: Binding(get: { model.readOnly }, set: { model.readOnly = $0 })) {
                        Text("Connect read-only")
                        Text("The agent can read sessions but cannot write action items or a summary.")
                    }
                    .toggleStyle(CardToggleStyle())
                }
            }
        }
    }

    /// In the guide: the agents that are on this Mac first. All of them when none is.
    private var visibleRows: [AgentsModel.Row] {
        guard compact else { return model.rows }
        let here = model.rows.filter { $0.state != .notInstalled }
        return here.isEmpty ? model.rows : here
    }
}

struct AgentRow: View {
    let model: AgentsModel
    let row: AgentsModel.Row
    var compact = false

    private var pending: AgentConfigChange? { model.pending?.client == row.client ? model.pending : nil }

    /// The inset of a row in Settings. The read-only switch below the rows has the same one.
    static let padding: CGFloat = 14

    var body: some View {
        Card(padding: compact ? 10 : Self.padding) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(color).frame(width: 24)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.client.label).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text)
                        Text(line).font(.system(size: 12)).foregroundStyle(Palette.textSecondary).lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    button.place("agent button")
                }
                if let pending { confirm(pending) }
                if let failure = model.failures[row.client] {
                    Label(failure, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(Palette.coralText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.client.label): \(line)")
    }

    @ViewBuilder private var button: some View {
        if model.busy == row.client {
            ProgressView().controlSize(.small).accessibilityLabel("Working")
        } else if pending == nil {
            switch row.state {
            case .connected: Button("Disconnect") { model.askDisconnect(row.client) }.buttonStyle(QuietButton())
            case .notConnected: Button("Connect") { model.askConnect(row.client) }.buttonStyle(CoralButton())
            case .notInstalled: Button("Copy config") { copyToClipboard(model.snippet(row.client)) }.buttonStyle(QuietButton())
                .help("Not found on this Mac. Copy the entry for its config.")
            }
        }
    }

    /// What the click will change, word for word, and the button that does it.
    private func confirm(_ change: AgentConfigChange) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(change.summary).font(.system(size: 12.5)).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
            if !change.detail.isEmpty {
                Text(change.detail).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Palette.textSecondary)
                    .textSelection(.enabled).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.field))
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { model.cancel() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                Button(change.connect ? "Connect" : "Disconnect") { model.confirm() }.buttonStyle(CoralButton())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .transition(.opacity)
    }

    private var line: String {
        switch row.state {
        case .notInstalled: return "Not found on this Mac"
        case .notConnected: return "Not connected"
        case .connected(let readOnly):
            let tools = model.tools[row.client].map { " · \($0) tools" } ?? ""
            return (readOnly ? "Connected, read-only" : "Connected") + tools
        }
    }

    private var symbol: String {
        switch row.state {
        case .connected: return "checkmark.circle.fill"
        case .notConnected: return "circle.dashed"
        case .notInstalled: return "minus.circle"
        }
    }

    private var color: Color {
        switch row.state {
        case .connected: return Palette.others
        case .notConnected: return Palette.coralText
        case .notInstalled: return Palette.textTertiary
        }
    }
}

/// "Use another agent": the JSON and TOML entries to copy.
struct OtherAgentCard: View {
    let model: AgentsModel
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Use another agent")
            HStack(spacing: 8) {
                copy("Copy JSON", model.snippet(nil))
                copy("Copy TOML", model.snippet(.codex))
                copy("Copy command", AgentConnector.shell(["claude", "mcp", "add", "--scope", "user", "annotate", "--",
                                                           AgentConnection.tool.path] + AgentConnector.arguments(readOnly: model.readOnly)))
            }
        }
    }

    private func copy(_ title: String, _ text: String) -> some View {
        Button {
            copyToClipboard(text)
            copied = title
            Task { try? await Task.sleep(for: .seconds(1.4)); copied = nil }
        } label: {
            Label(copied == title ? "Copied" : title, systemImage: copied == title ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(QuietButton())
    }
}

/// "Connect your agent…" from the share menu and ⌘K: the agent rows in a sheet.
struct AgentsSheet: View {
    let state: SessionsState
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageTitle("Connect your AI agent", detail: "Your agent can then search your sessions, read what was said, and look at your drawings.")
            ScrollView { AgentsPane(store: state.settings, state: state) }.frame(maxHeight: 520)
            HStack { Spacer(); Button("Done", action: onClose).buttonStyle(QuietButton(size: .large)).keyboardShortcut(.cancelAction) }
        }
        .padding(28)
        .frame(width: 560)
        .background(Palette.ground)
        .onExitCommand(perform: onClose)
    }
}
