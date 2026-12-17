import Foundation

/// The agents that Annotate can connect to its MCP server, one row each in
/// Settings › Agents and in step 2 of the agent guide.
///
/// The formats come from the documentation of each agent (December 2026):
/// Claude Code `claude mcp add --scope user` (`~/.claude.json`), Codex
/// `codex mcp add` (`~/.codex/config.toml`, `[mcp_servers.<name>]`), Claude
/// desktop `claude_desktop_config.json` (`mcpServers`), Cursor
/// `~/.cursor/mcp.json` (`mcpServers`), and VS Code user `mcp.json`
/// (`servers`, with `"type": "stdio"`).
public enum AgentClient: String, Sendable, CaseIterable, Codable, Identifiable {
    case claudeCode = "claude_code"
    case codex
    case claudeDesktop = "claude_desktop"
    case cursor
    case vscode

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .claudeDesktop: return "Claude desktop"
        case .cursor: return "Cursor"
        case .vscode: return "VS Code"
        }
    }

    /// The command line agent that Annotate can start for "Run it for me".
    public var localAgent: LocalAgent? {
        switch self {
        case .claudeCode: return .claudeCode
        case .codex: return .codex
        default: return nil
        }
    }

    /// How the config file lists servers.
    public enum Format: Sendable, Equatable {
        /// `{"mcpServers": {"annotate": {"command": …, "args": […]}}}`
        case mcpServers
        /// `{"servers": {"annotate": {"type": "stdio", "command": …, "args": […]}}}`
        case servers
        /// `[mcp_servers.annotate]` with `command` and `args`.
        case toml
    }

    public var format: Format {
        switch self {
        case .codex: return .toml
        case .vscode: return .servers
        default: return .mcpServers
        }
    }

    /// The file that holds the server list of the person, inside `home`.
    public func configFile(home: URL) -> URL {
        switch self {
        case .claudeCode: return home.appendingPathComponent(".claude.json")
        case .codex: return home.appendingPathComponent(".codex/config.toml")
        case .claudeDesktop: return home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
        case .cursor: return home.appendingPathComponent(".cursor/mcp.json")
        case .vscode: return home.appendingPathComponent("Library/Application Support/Code/User/mcp.json")
        }
    }

    /// The app bundle that shows the agent is on this Mac, for the agents that are apps.
    var appName: String? {
        switch self {
        case .claudeDesktop: return "Claude.app"
        case .cursor: return "Cursor.app"
        case .vscode: return "Visual Studio Code.app"
        case .claudeCode, .codex: return nil
        }
    }

    /// The path of the config file as the person reads it, with `~`.
    public func displayPath(home: URL) -> String {
        let path = configFile(home: home).path
        return path.hasPrefix(home.path + "/") ? "~" + path.dropFirst(home.path.count) : path
    }
}

/// Where an agent stands with Annotate.
public enum AgentConnectionState: Sendable, Equatable {
    case notInstalled
    case notConnected
    case connected(readOnly: Bool)

    public var isConnected: Bool { if case .connected = self { return true }; return false }
}

/// One change to the agent config, shown to the person before the click that makes it.
public struct AgentConfigChange: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Runs the agent's own command, for example `claude mcp add …`.
        case command(executable: URL, arguments: [String])
        /// Adds or removes the `annotate` entry of a config file. Nothing else in the file changes.
        case file(URL)
    }

    public var client: AgentClient
    public var connect: Bool
    public var kind: Kind
    /// One sentence for the person, for example "Adds a server named annotate to ~/.cursor/mcp.json."
    public var summary: String
    /// The command line, or the entry, exactly as it is written.
    public var detail: String
}

/// Finds agents, plans and makes the one change of Connect and Disconnect, and checks the
/// result with a handshake. Every call takes `home` and `applications`, so tests run in a
/// temp folder and never see the config of the person.
public struct AgentConnector: Sendable {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case unreadable(String)
        case command(String)
        case handshake(String)

        public var description: String {
            switch self {
            case .unreadable(let path): return "Annotate cannot read \(path). Copy the config and add it by hand."
            case .command(let text): return text
            case .handshake(let text): return "The server did not answer: \(text)"
            }
        }
    }

    /// The name of the server in each agent.
    public static let serverName = "annotate"

    public var home: URL
    public var applications: [URL]
    public var env: [String: String]
    /// The `annotate` executable that the agents start, for example the one in the app bundle.
    public var tool: URL

    public init(tool: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                applications: [URL] = [URL(fileURLWithPath: "/Applications")],
                env: [String: String] = ProcessInfo.processInfo.environment) {
        self.tool = tool
        self.home = home
        self.applications = applications
        self.env = env
    }

    /// The arguments of the server in the agent config.
    public static func arguments(readOnly: Bool) -> [String] { readOnly ? ["mcp", "--read-only"] : ["mcp"] }

    // MARK: Find

    /// The command line of the agent, when it has one on this Mac.
    public func executable(_ client: AgentClient) -> URL? {
        client.localAgent.flatMap { LocalAgentLocator.find($0, env: env, home: home, systemFolders: usesSystemFolders) }
    }

    /// Only the real home looks in /opt/homebrew/bin and /usr/local/bin. Another home (a test) never
    /// finds a real agent there, so it can never run one.
    public var usesSystemFolders: Bool {
        home.standardizedFileURL.resolvingSymlinksInPath().path
            == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath().path
    }

    public func isInstalled(_ client: AgentClient) -> Bool {
        if executable(client) != nil { return true }
        if let app = client.appName,
           applications.contains(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent(app).path) }) { return true }
        // An app that ran once leaves its config folder.
        let folder = client.configFile(home: home).deletingLastPathComponent()
        return client != .claudeCode && client != .codex && FileManager.default.fileExists(atPath: folder.path)
            || FileManager.default.fileExists(atPath: client.configFile(home: home).path)
    }

    public func state(_ client: AgentClient) -> AgentConnectionState {
        if let entry = entry(client) { return .connected(readOnly: entry.contains("--read-only")) }
        return isInstalled(client) ? .notConnected : .notInstalled
    }

    /// The arguments of the `annotate` entry in the config of the agent, or nil when there is none.
    public func entry(_ client: AgentClient) -> [String]? {
        let file = client.configFile(home: home)
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        switch client.format {
        case .toml:
            return TOMLServers.entry(Self.serverName, in: text)
        case .mcpServers, .servers:
            guard let object = Self.jsonObject(text),
                  let servers = object[client.format == .servers ? "servers" : "mcpServers"] as? [String: Any],
                  let server = servers[Self.serverName] as? [String: Any] else { return nil }
            return (server["args"] as? [String]) ?? []
        }
    }

    // MARK: Plan

    /// The change that Connect makes. Claude Code and Codex use their own command when it is there:
    /// `~/.claude.json` is a file that Claude Code writes all the time.
    public func connectChange(_ client: AgentClient, readOnly: Bool = false) -> AgentConfigChange {
        let args = Self.arguments(readOnly: readOnly)
        let file = client.configFile(home: home)
        if let exe = executable(client) {
            let arguments: [String] = client == .claudeCode
                ? ["mcp", "add", "--scope", "user", Self.serverName, "--", tool.path] + args
                : ["mcp", "add", Self.serverName, "--", tool.path] + args
            return AgentConfigChange(client: client, connect: true, kind: .command(executable: exe, arguments: arguments),
                                     summary: "Runs \(exe.lastPathComponent) mcp add. It adds a server named annotate to \(client.displayPath(home: home)).",
                                     detail: Self.shell([exe.lastPathComponent] + arguments))
        }
        return AgentConfigChange(client: client, connect: true, kind: .file(file),
                                 summary: "Adds a server named annotate to \(client.displayPath(home: home)). Nothing else in the file changes.",
                                 detail: snippet(client, readOnly: readOnly))
    }

    /// The change that Disconnect makes: it removes exactly the entry that Connect added.
    public func disconnectChange(_ client: AgentClient) -> AgentConfigChange {
        let file = client.configFile(home: home)
        if let exe = executable(client) {
            let arguments: [String] = client == .claudeCode
                ? ["mcp", "remove", "--scope", "user", Self.serverName]
                : ["mcp", "remove", Self.serverName]
            return AgentConfigChange(client: client, connect: false, kind: .command(executable: exe, arguments: arguments),
                                     summary: "Runs \(exe.lastPathComponent) mcp remove. It removes the server named annotate.",
                                     detail: Self.shell([exe.lastPathComponent] + arguments))
        }
        return AgentConfigChange(client: client, connect: false, kind: .file(file),
                                 summary: "Removes the server named annotate from \(client.displayPath(home: home)).",
                                 detail: "")
    }

    /// The entry to copy, for an agent that Annotate does not write to, or for "Use another agent".
    public func snippet(_ client: AgentClient?, readOnly: Bool = false) -> String {
        let args = Self.arguments(readOnly: readOnly)
        let list = args.map { "\"\($0)\"" }.joined(separator: ", ")
        let command = Self.jsonString(tool.path)
        switch client?.format ?? .mcpServers {
        case .toml:
            return "[mcp_servers.annotate]\ncommand = \(command)\nargs = [\(list)]\n"
        case .servers:
            return "{\n  \"servers\": {\n    \"annotate\": { \"type\": \"stdio\", \"command\": \(command), \"args\": [\(list)] }\n  }\n}"
        case .mcpServers:
            return "{\n  \"mcpServers\": {\n    \"annotate\": { \"command\": \(command), \"args\": [\(list)] }\n  }\n}"
        }
    }

    // MARK: Make the change

    /// Makes the change. Runs a command with `run`, so a test can see it without a real agent.
    public func apply(_ change: AgentConfigChange, readOnly: Bool = false,
                      run: (URL, [String]) throws -> (status: Int32, output: String) = AgentConnector.runProcess) throws {
        switch change.kind {
        case .command(let exe, let arguments):
            let result = try run(exe, arguments)
            guard result.status == 0 else {
                let last = result.output.split(separator: "\n").last.map(String.init) ?? "exit \(result.status)"
                throw Failure.command(last)
            }
        case .file(let file):
            try edit(change.client, file: file, connect: change.connect, readOnly: readOnly)
        }
    }

    /// Adds or removes the `annotate` entry. Other entries and keys stay. A file that does not
    /// parse is left alone.
    func edit(_ client: AgentClient, file: URL, connect: Bool, readOnly: Bool) throws {
        let fm = FileManager.default
        let existing = try? String(contentsOf: file, encoding: .utf8)
        if !connect && existing == nil { return }
        let args = Self.arguments(readOnly: readOnly)
        let out: String
        switch client.format {
        case .toml:
            let text = TOMLServers.remove(Self.serverName, from: existing ?? "")
            out = connect ? TOMLServers.add(Self.serverName, command: tool.path, args: args, to: text) : text
        case .mcpServers, .servers:
            var object: [String: Any] = [:]
            if let existing, !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let parsed = Self.jsonObject(existing) else { throw Failure.unreadable(client.displayPath(home: home)) }
                object = parsed
            }
            let key = client.format == .servers ? "servers" : "mcpServers"
            var servers = object[key] as? [String: Any] ?? [:]
            if connect {
                var server: [String: Any] = ["command": tool.path, "args": args]
                if client.format == .servers { server["type"] = "stdio" }
                servers[Self.serverName] = server
            } else {
                servers.removeValue(forKey: Self.serverName)
            }
            object[key] = servers
            let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            out = String(decoding: data, as: UTF8.self) + "\n"
        }
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(out.utf8).write(to: file, options: .atomic)
    }

    @Sendable public static func runProcess(_ exe: URL, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = exe
        p.arguments = arguments
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ClaudeLocator.searchPath(env: env)
        p.environment = env
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (p.terminationStatus, out)
    }

    // MARK: Handshake

    /// Starts the server as the agent would, sends `initialize` and `tools/list`, and returns the
    /// number of tools. It calls no tool, so it reads no session.
    public static func handshake(command: URL, arguments: [String], timeout: TimeInterval = 8) throws -> Int {
        let p = Process()
        p.executableURL = command
        p.arguments = arguments
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw Failure.handshake(error.localizedDescription) }
        defer { if p.isRunning { p.terminate() } }
        let lines = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"annotate-connect-check","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
        ]
        input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))

        let fd = output.fileHandleForReading.fileDescriptor
        let deadline = Date().addingTimeInterval(timeout)
        var rest = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while Date() < deadline {
            var waiter = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&waiter, 1, 100)
            if ready == 0 { continue }
            if ready < 0 { if errno == EINTR { continue }; break }
            let count = read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            rest.append(contentsOf: buffer[0..<count])
            while let end = rest.firstIndex(of: 0x0A) {
                let line = String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
                rest.removeSubrange(rest.startIndex...end)
                guard let reply = JSONValue.parse(line), reply["id"]?.intValue == 2 else { continue }
                if let message = reply["error"]?["message"]?.stringValue { throw Failure.handshake(message) }
                guard case .array(let tools)? = reply["result"]?["tools"] else { throw Failure.handshake("no tool list") }
                try? input.fileHandleForWriting.close()
                return tools.count
            }
        }
        throw Failure.handshake("no answer in \(Int(timeout)) s")
    }

    // MARK: Helpers

    static func jsonObject(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    static func jsonString(_ s: String) -> String { JSONValue.string(s).text() }

    /// A command line as the person types it: words with a space or a quote are quoted.
    public static func shell(_ words: [String]) -> String {
        words.map { w in
            w.isEmpty || w.contains(where: { " \"'$\\`".contains($0) }) ? "'" + w.replacingOccurrences(of: "'", with: "'\\''") + "'" : w
        }.joined(separator: " ")
    }
}

/// The few TOML lines of one server in `~/.codex/config.toml`. Line based: Annotate
/// adds and removes its own table and leaves every other line as it is.
enum TOMLServers {
    static func header(_ line: Substring) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("["), let end = t.firstIndex(of: "]") else { return nil }
        return t[t.index(after: t.startIndex)..<end].trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
    }

    /// True for the table of the server and its sub-tables, for example `mcp_servers.annotate.env`.
    static func owns(_ table: String, _ name: String) -> Bool {
        let base = ["mcp_servers.\(name)", "mcp_servers.\"\(name)\""]
        return base.contains { table == $0 || table.hasPrefix($0 + ".") }
    }

    static func entry(_ name: String, in text: String) -> [String]? {
        var inside = false, found = false
        var args: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if let table = header(line) { inside = owns(table, name) && !table.contains("\(name)."); found = found || inside; continue }
            guard inside else { continue }
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("args"), let eq = t.firstIndex(of: "=") {
                let value = t[t.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                if case .array(let list)? = JSONValue.parse(value) { args = list.compactMap(\.stringValue) }
            }
        }
        return found ? args : nil
    }

    static func remove(_ name: String, from text: String) -> String {
        var out: [Substring] = []
        var skipping = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if let table = header(line) { skipping = owns(table, name) }
            if !skipping { out.append(line) }
        }
        // No run of blank lines where the table was.
        var joined = out.joined(separator: "\n")
        while joined.contains("\n\n\n") { joined = joined.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return joined
    }

    static func add(_ name: String, command: String, args: [String], to text: String) -> String {
        var base = text
        while base.hasSuffix("\n\n") { base.removeLast() }
        if !base.isEmpty && !base.hasSuffix("\n") { base += "\n" }
        if !base.isEmpty { base += "\n" }
        let list = args.map { JSONValue.string($0).text() }.joined(separator: ", ")
        return base + "[mcp_servers.\(name)]\ncommand = \(JSONValue.string(command).text())\nargs = [\(list)]\n"
    }
}
