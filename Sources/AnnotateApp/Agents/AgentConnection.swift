import AnnotateCore
import AppKit
import Observation
import SwiftUI

/// Connects Claude Code on this Mac to the sessions, through `annotate mcp`.
@MainActor
@Observable
final class AgentConnection {
    enum Status: Equatable { case unknown, noClaude, notConnected, working, connected, failed(String) }
    private(set) var status: Status = .unknown
    @ObservationIgnored var locate: () -> URL? = { ClaudeLocator.find() }

    /// The command-line tool inside the app.
    static var tool: URL {
        let inApp = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/annotate")
        return FileManager.default.isExecutableFile(atPath: inApp.path) ? inApp
            : URL(fileURLWithPath: "/Applications/Annotate.app/Contents/Helpers/annotate")
    }

    static var command: String { "claude mcp add --scope user annotate -- \"\(tool.path)\" mcp" }

    /// The entry for any other agent that reads a JSON list of MCP servers.
    static var json: String {
        "{\n  \"mcpServers\": {\n    \"annotate\": { \"command\": \"\(tool.path)\", \"args\": [\"mcp\"] }\n  }\n}"
    }

    func check() {
        guard status != .working else { return }
        guard locate() != nil else { status = .noClaude; return }
        let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
        Task {
            status = await Task.detached { Self.isListed(config) }.value ? .connected : .notConnected
        }
    }

    /// Looks only for the name of this server in the user's list of servers.
    private nonisolated static func isListed(_ config: URL) -> Bool {
        guard let data = try? Data(contentsOf: config),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = json["mcpServers"] as? [String: Any] else { return false }
        return servers["annotate"] != nil
    }

    func connect() { run(["mcp", "add", "--scope", "user", "annotate", "--", Self.tool.path, "mcp"], done: .connected) }
    func disconnect() { run(["mcp", "remove", "--scope", "user", "annotate"], done: .notConnected) }

    private func run(_ arguments: [String], done: Status) {
        guard let claude = locate() else { status = .noClaude; return }
        status = .working
        Task {
            let error = await Task.detached(priority: .userInitiated) { () -> String? in
                let p = Process(), pipe = Pipe()
                p.executableURL = claude
                p.arguments = arguments
                p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
                p.standardOutput = pipe
                p.standardError = pipe
                do { try p.run() } catch { return "\(error.localizedDescription)" }
                let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                p.waitUntilExit()
                return p.terminationStatus == 0 ? nil : String(out.suffix(200))
            }.value
            status = error.map(Status.failed) ?? done
        }
    }
}

/// The sheet that connects an agent: one button, or a line to copy.
struct AgentSheet: View {
    let model: AgentConnection
    let onClose: () -> Void
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageTitle("Connect your AI agent", detail: "Your agent can then search your sessions, read what was said, and look at your drawings.")
            Card {
                HStack(spacing: 12) {
                    Image(systemName: symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(color).frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Claude Code").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                        Text(line).font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    switch model.status {
                    case .connected: Button("Disconnect") { model.disconnect() }.buttonStyle(QuietButton())
                    case .working, .unknown: ProgressView().controlSize(.small)
                    case .noClaude: EmptyView()
                    case .notConnected, .failed: Button("Connect") { model.connect() }.buttonStyle(CoralButton())
                    }
                }
            }
            if model.status == .connected {
                Card {
                    VStack(alignment: .leading, spacing: 6) {
                        SectionTitle("Ask it")
                        ForEach(["“What did we decide in my last meeting?”", "“Find where someone mentioned pricing and show me the screen.”",
                                 "“Turn the drawings of today’s review into a to-do list.”"], id: \.self) {
                            Text($0).font(.system(size: 13)).foregroundStyle(Palette.text).textSelection(.enabled)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("Another agent")
                HStack(spacing: 8) {
                    copy("Copy command", AgentConnection.command)
                    copy("Copy JSON setup", AgentConnection.json)
                }
                Text("The agent reads sessions on this Mac. It can add to-dos and a summary. It cannot change your recordings.")
                    .font(.system(size: 12)).foregroundStyle(Palette.textTertiary).fixedSize(horizontal: false, vertical: true)
            }
            HStack { Spacer(); Button("Done", action: onClose).buttonStyle(QuietButton(size: .large)).keyboardShortcut(.defaultAction) }
        }
        .padding(28)
        .frame(width: 520)
        .background(Palette.ground)
        .onAppear { model.check() }
        .onExitCommand(perform: onClose)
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

    private var symbol: String {
        switch model.status {
        case .connected: return "checkmark.circle.fill"
        case .failed, .noClaude: return "exclamationmark.circle"
        default: return "sparkles"
        }
    }

    private var color: Color { model.status == .connected ? Palette.others : Palette.coralText }

    private var line: String {
        switch model.status {
        case .connected: return "Connected. It works in each new Claude Code session."
        case .notConnected, .unknown: return "Not connected yet. One click adds Annotate."
        case .working: return "Connecting…"
        case .noClaude: return "Claude Code is not on this Mac. Use one of the lines below in your agent."
        case .failed(let why): return "That did not work. \(why)"
        }
    }
}
