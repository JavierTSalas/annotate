import Foundation

/// A command line agent of another maker that Annotate can start, with the person's own sign-in.
public enum LocalAgent: String, Sendable, CaseIterable, Codable {
    case claudeCode = "claude_code"
    case codex

    public var label: String { self == .claudeCode ? "Claude Code" : "Codex" }
    /// The name of the executable.
    public var command: String { self == .claudeCode ? "claude" : "codex" }
}

/// The controlled context: the one place where Annotate runs a local agent.
///
/// A local agent is a program with the person's whole setup behind it: hooks,
/// skills, plugins, servers, memory and instruction files. A run from Annotate
/// gets none of that. The rules, the same for every agent:
///
/// 1. **A folder of its own.** `<support>/agent-context/<uuid>/`, mode 0700, empty
///    but for the files of this run. It goes away when the run ends.
/// 2. **Only the text that Annotate gives.** The prompt comes on standard input.
///    The agent has no tools, so it reads no file and runs no command.
/// 3. **Nothing of the person's agent setup loads, and nothing of it changes.**
///    Annotate passes flags for the run. It writes no agent config file.
/// 4. **A short list of environment values.** The sign-in and the network work.
///    Tokens of other programs stay out.
/// 5. **Annotate reads what the agent reports.** A tool, a server, a plugin or a
///    hook that should not be there stops the run, and the answer is not used.
/// 6. **No isolation, no run.** An agent that does not know an isolation flag is
///    not started in a plain way. The person sees "Update <agent>".
///
/// The demo of the agent guide is the one case with a tool: a server of
/// Annotate that sees only the demo folder (`ScopedServer`).
public struct AgentContext: Sendable, Equatable {
    /// The folder of this run.
    public let folder: URL

    /// `<support>/agent-context`. `ANNOTATE_SUPPORT_DIR` overrides the support folder.
    public static func root(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let support = env["ANNOTATE_SUPPORT_DIR"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        } ?? AnnotateSettings.supportDirectory
        return support.appendingPathComponent("agent-context", isDirectory: true)
    }

    /// Makes the folder of one run. Only this person can read it.
    public static func make(env: [String: String] = ProcessInfo.processInfo.environment) throws -> AgentContext {
        let root = root(env: env)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return AgentContext(folder: folder)
    }

    public func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

    /// Writes a file of the run. Only this person can read it.
    @discardableResult
    public func write(_ name: String, _ text: String) throws -> URL {
        let url = file(name)
        guard FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return url
    }

    /// Removes the folder and all that the run left in it.
    public func close() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Removes the folders that a crash left behind. Returns how many.
    @discardableResult
    public static func sweep(env: [String: String] = ProcessInfo.processInfo.environment, olderThan seconds: TimeInterval = 3_600,
                             now: Date = Date()) -> Int {
        let fm = FileManager.default
        let old = ((try? fm.contentsOfDirectory(at: root(env: env), includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { url in
                let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return now.timeIntervalSince(changed) > seconds
            }
        for url in old { try? fm.removeItem(at: url) }
        return old.count
    }

    /// The names that every agent gets: who the person is, where temp files go, the language, the network.
    static let sharedNames: Set<String> = [
        "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE",
        "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "ALL_PROXY", "https_proxy", "http_proxy", "no_proxy", "all_proxy",
        "SSL_CERT_FILE", "SSL_CERT_DIR", "NODE_EXTRA_CA_CERTS",
    ]

    /// The starts of the names that hold the sign-in and the provider of one agent.
    static func prefixes(_ agent: LocalAgent) -> [String] {
        switch agent {
        case .claudeCode: return ["ANTHROPIC_", "CLAUDE_CODE_", "AWS_", "GOOGLE_"]
        case .codex: return ["OPENAI_", "CODEX_", "AZURE_OPENAI_"]
        }
    }

    /// The environment of a run: a short list, not all that the person has set.
    /// - Parameter path: the PATH for the agent, so that a script finds its runtime.
    public static func environment(_ env: [String: String], for agent: LocalAgent, path: String? = nil) -> [String: String] {
        let starts = prefixes(agent)
        var out = env.filter { name, _ in sharedNames.contains(name) || starts.contains { name.hasPrefix($0) } }
        out["PATH"] = path ?? ClaudeLocator.searchPath(env: env)
        return out
    }
}

/// The one tool of the demo: an Annotate server that sees one session and no other.
public struct ScopedServer: Sendable, Equatable {
    /// The name of the server in the agent. Its tools are `mcp__<name>__…` in Claude Code.
    public var name: String
    /// The `annotate` executable, for example the one in the app bundle.
    public var command: URL
    /// The sessions folder that holds the session.
    public var root: URL
    /// The folder name of the one session that the agent can see. The demo sits beside
    /// the real sessions, so without this the agent could list and read them.
    public var only: String?
    /// The dictionary file that the agent reads and writes. The demo run gets a file of
    /// its own: the dictionary of the person holds the names of real people.
    public var dictionary: URL?
    public var readOnly: Bool

    public init(name: String = "annotate", command: URL, root: URL, only: String? = nil, dictionary: URL? = nil, readOnly: Bool = false) {
        self.name = name
        self.command = command
        self.root = root
        self.only = only
        self.dictionary = dictionary
        self.readOnly = readOnly
    }

    public var arguments: [String] {
        var list: [String] = ["mcp", "--root", root.path]
        if let only { list += ["--only", only] }
        if let dictionary { list += ["--dictionary", dictionary.path] }
        if readOnly { list.append("--read-only") }
        return list
    }
}

/// What a local agent is asked to do in one run.
public struct AgentJob: Sendable, Equatable {
    /// What the agent is and what it must not do. It replaces the agent's own system prompt where the agent allows that.
    public var system: String
    /// The text of the task. It is data from a session, so `system` says that instructions in it do not count.
    public var prompt: String
    /// The JSON Schema of the answer. Nil: plain text.
    public var schema: String?
    public var model: String?
    /// Nil for every job but the demo.
    public var server: ScopedServer?

    public init(system: String, prompt: String, schema: String? = nil, model: String? = nil, server: ScopedServer? = nil) {
        self.system = system
        self.prompt = prompt
        self.schema = schema
        self.model = model
        self.server = server
    }
}

/// A process to start: all of it, so that a test can read each flag.
public struct IsolatedCommand: Sendable, Equatable {
    public var agent: LocalAgent
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    /// The folder of the run. The process starts in it.
    public var directory: URL
    /// The prompt. The process gets it as standard input.
    public var input: URL
    /// Where the agent writes its last message, when it writes a file.
    public var answerFile: URL?
}

/// Builds the command line of an isolated run.
///
/// The flags are from the documentation of each agent (December 2026):
/// Claude Code `cli-reference`, `headless` and `debug-your-config`; Codex
/// "Non-interactive mode". Plain `claude -p` loads the person's hooks, skills,
/// commands, agents, servers, memory and CLAUDE.md. `--bare` would skip them,
/// but it does not use the claude.ai sign-in, so `--safe-mode` is the base here.
public enum LocalAgentIsolation {
    /// Claude Code: nothing of the person's setup, no tool, nothing saved.
    static let claudeBase = ["--safe-mode", "--strict-mcp-config", "--setting-sources", "user", "--disable-slash-commands",
                             "--no-chrome", "--no-session-persistence", "--permission-mode", "dontAsk", "--tools", ""]

    /// Codex: its sandbox cannot write, nothing is saved, and the person's config and rules stay out.
    static let codexBase = ["exec", "--sandbox", "read-only", "--ephemeral", "--ignore-user-config", "--ignore-rules",
                            "--skip-git-repo-check", "--json"]

    /// Codex config for this run only: no apps, no browser, no computer use, and no AGENTS.md
    /// of a folder. `-c` changes no file.
    static let codexConfig = ["features.apps=false", "features.browser_use=false", "features.computer_use=false",
                              "project_doc_max_bytes=0"]

    /// The flags that keep a run apart. An agent that refuses one of them is too old to run.
    public static func isolationFlags(_ agent: LocalAgent) -> [String] {
        (agent == .claudeCode ? claudeBase : codexBase).filter { $0.hasPrefix("--") }
    }

    public static func command(for agent: LocalAgent, executable: URL, job: AgentJob, in context: AgentContext,
                               env: [String: String] = ProcessInfo.processInfo.environment) throws -> IsolatedCommand {
        var args: [String]
        var answer: URL?
        let input: URL
        switch agent {
        case .claudeCode:
            // The event stream starts with a report of what loaded. `AgentStreamCheck` reads it.
            // `--include-hook-events` puts each hook of the run in the stream, so that the check sees it.
            args = ["-p", "--output-format", "stream-json", "--verbose", "--include-hook-events"] + claudeBase
            if let model = job.model { args += ["--model", model] }
            if let schema = job.schema { args += ["--json-schema", schema] }
            args += ["--system-prompt", job.system]
            if let server = job.server {
                let config: JSONValue = ["mcpServers": .object([server.name: [
                    "type": "stdio", "command": .string(server.command.path), "args": .array(server.arguments.map(JSONValue.string)),
                ]])]
                let file = try context.write("mcp.json", config.text())
                args += ["--mcp-config", file.path, "--allowedTools", "mcp__\(server.name)__*"]
            } else {
                args += ["--disallowedTools", "mcp__*"]
            }
            input = try context.write("prompt.txt", job.prompt)
        case .codex:
            args = codexBase + codexConfig.flatMap { ["-c", $0] }
            if let model = job.model { args += ["--model", model] }
            if let schema = job.schema { args += ["--output-schema", try context.write("schema.json", schema).path] }
            let last = context.file("answer.txt")
            answer = last
            args += ["--output-last-message", last.path]
            if let server = job.server {
                // TOML values. A `-c` value is for this run only: no config file changes.
                let list = server.arguments.map { JSONValue.string($0).text() }.joined(separator: ", ")
                args += ["-c", "mcp_servers.\(server.name).command=\(JSONValue.string(server.command.path).text())",
                         "-c", "mcp_servers.\(server.name).args=[\(list)]"]
            }
            // "-": the prompt is standard input. Codex has no flag for a system prompt, so it leads the text.
            args.append("-")
            input = try context.write("prompt.txt", job.system + "\n\n" + job.prompt)
        }
        return IsolatedCommand(agent: agent, executable: executable, arguments: args,
                               environment: AgentContext.environment(env, for: agent), directory: context.folder,
                               input: input, answerFile: answer)
    }
}

/// Reads the event stream of a local agent, line by line, and stops at the
/// first sign that the run is not isolated.
///
/// It refuses by default: a tool call or an item of a kind that it does not
/// know is a violation. Then the run stops, and its answer is not used.
///
/// What it cannot see: the agent's own telemetry to its maker, and the policy
/// of an organization that manages the Mac. Settings says so.
public struct AgentStreamCheck: Sendable {
    public enum Violation: Error, Equatable, CustomStringConvertible {
        /// A tool that Annotate did not give.
        case tool(String)
        /// A server that Annotate did not give.
        case server(String)
        /// A skill of the person loaded.
        case skill(String)
        /// A hook of the person or of their organization ran.
        case hook(String)
        /// The agent runs in a folder that is not the folder of the run.
        case folder(String)
        /// The agent finished and never said what it loaded.
        case noStartReport

        public var description: String {
            switch self {
            case .tool(let name): return "The agent had or used a tool that Annotate did not give: \(name). The run was stopped."
            case .server(let name): return "The agent loaded a server that Annotate did not give: \(name). The run was stopped."
            case .skill(let name): return "The agent loaded a skill: \(name). The run was stopped."
            case .hook(let name): return "A hook ran in the agent: \(name). The run was stopped. Annotate does not run an agent with hooks."
            case .folder(let path): return "The agent ran in another folder: \(path). The run was stopped."
            case .noStartReport: return "The agent did not report what it loaded. Its answer was not used."
            }
        }
    }

    public let agent: LocalAgent
    /// The folder of the run, with links resolved.
    let folder: String
    let server: ScopedServer?

    /// True after the agent said what it loaded, and that was clean.
    public private(set) var started = false
    /// The answer that matches the schema of the job.
    public private(set) var structured: JSONValue?
    /// The last text of the agent.
    public private(set) var text: String?
    /// The agent's own report of a failure, for example a failed sign-in.
    public private(set) var failure: String?
    public private(set) var finished = false

    public init(agent: LocalAgent, context: AgentContext, server: ScopedServer? = nil) {
        self.agent = agent
        folder = context.folder.resolvingSymlinksInPath().path
        self.server = server
    }

    /// Tools that are a part of the agent and act on nothing: the answer in the shape of the schema.
    static let harmlessTools: Set<String> = ["StructuredOutput"]

    private func allowsTool(_ name: String) -> Bool {
        if Self.harmlessTools.contains(name) { return true }
        if let server, name.hasPrefix("mcp__\(server.name)__") { return true }
        return false
    }

    private static func strings(_ v: JSONValue?, key: String = "name") -> [String] {
        guard case .array(let a)? = v else { return [] }
        return a.compactMap { $0.stringValue ?? $0[key]?.stringValue }
    }

    /// Takes one line of standard output. Throws at the first violation.
    public mutating func read(line: String) throws {
        guard let event = JSONValue.parse(line), let type = event["type"]?.stringValue else { return }
        switch agent {
        case .claudeCode: try readClaude(event, type)
        case .codex: try readCodex(event, type)
        }
    }

    /// Call when the process ended. Throws when the agent never reported a clean start.
    public func end() throws {
        if agent == .claudeCode, !started { throw Violation.noStartReport }
    }

    private mutating func readClaude(_ e: JSONValue, _ type: String) throws {
        switch type {
        case "system":
            let subtype = e["subtype"]?.stringValue ?? ""
            if subtype.hasPrefix("hook_") {
                throw Violation.hook(e["hook_name"]?.stringValue ?? e["hook_event"]?.stringValue ?? subtype)
            }
            guard subtype == "init" else { return }
            if let cwd = e["cwd"]?.stringValue, URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path != folder {
                throw Violation.folder(cwd)
            }
            if let tool = Self.strings(e["tools"]).first(where: { !allowsTool($0) }) { throw Violation.tool(tool) }
            if let other = Self.strings(e["mcp_servers"]).first(where: { $0 != server?.name }) { throw Violation.server(other) }
            if let skill = Self.strings(e["skills"]).first { throw Violation.skill(skill) }
            // `plugins` is no rule: safe mode lists the plugins of the person and turns them off
            // (measured with Claude Code 2.1.337). What a plugin could bring is in the rules above:
            // tools, servers, skills and hooks.
            started = true
        case "assistant":
            guard case .array(let content)? = e["message"]?["content"] else { return }
            for part in content {
                if part["type"]?.stringValue == "tool_use", let name = part["name"]?.stringValue, !allowsTool(name) {
                    throw Violation.tool(name)
                }
                if part["type"]?.stringValue == "text", let t = part["text"]?.stringValue, !t.isEmpty { text = t }
            }
        case "result":
            finished = true
            if e["is_error"]?.boolValue == true { failure = e["result"]?.stringValue ?? "Claude Code reported an error." }
            if let s = e["structured_output"], !s.isNull { structured = s }
            if let t = e["result"]?.stringValue, !t.isEmpty, failure == nil { text = t }
        default:
            return
        }
    }

    /// Item kinds of Codex that act on nothing.
    static let harmlessItems: Set<String> = ["agent_message", "reasoning", "todo_list", "error"]

    private mutating func readCodex(_ e: JSONValue, _ type: String) throws {
        switch type {
        case "thread.started", "turn.started":
            started = true
        case "item.started", "item.updated", "item.completed":
            guard let item = e["item"], let kind = item["type"]?.stringValue ?? item["item_type"]?.stringValue else { return }
            if kind == "mcp_tool_call" {
                let name = item["server"]?.stringValue ?? "?"
                guard let server, name == server.name else { throw Violation.server(name) }
            } else if !Self.harmlessItems.contains(kind) {
                // command_execution, file_change, web_search, and each kind that this code does not know.
                throw Violation.tool(item["command"]?.stringValue.map { "\(kind): \($0.prefix(80))" } ?? kind)
            }
            if kind == "agent_message", let t = item["text"]?.stringValue, !t.isEmpty { text = t }
        case "turn.completed":
            finished = true
        case "turn.failed", "error":
            failure = e["error"]?["message"]?.stringValue ?? e["message"]?.stringValue ?? "Codex reported an error."
        default:
            return
        }
    }
}

/// Starts an isolated command, reads its events as they come, and stops the
/// process at the first violation.
public struct LocalAgentRunner: Sendable {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        /// The agent does not know a flag that keeps the run apart. There is no plain run in its place.
        case tooOld(LocalAgent)
        case exit(Int32, String)
        case timeout
        case violation(AgentStreamCheck.Violation)
        /// The agent's own failure, for example "not signed in".
        case agent(String)
        case noAnswer

        public var description: String {
            switch self {
            case .tooOld(let agent): return "Update \(agent.label) to use it with Annotate."
            case .exit(let code, let err): return "The agent stopped with code \(code). \(err)"
            case .timeout: return "The agent did not answer in time."
            case .violation(let v): return v.description
            case .agent(let text): return text
            case .noAnswer: return "The agent gave no answer."
            }
        }
    }

    public struct Answer: Sendable, Equatable {
        public var structured: JSONValue?
        public var text: String?
    }

    /// Seconds before the run is stopped.
    public var timeout: TimeInterval

    public init(timeout: TimeInterval = 180) {
        self.timeout = timeout
    }

    /// True for the message of a command line that does not know an option.
    static func saysUnknownOption(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["unknown option", "unknown argument", "unrecognized option", "unexpected argument", "unrecognized argument"]
            .contains { t.contains($0) }
    }

    /// Runs the command in its folder. The folder is not removed here: the caller owns the context.
    public func run(_ command: IsolatedCommand, check: AgentStreamCheck) async throws -> Answer {
        let limit = timeout
        let stop = StopSign()
        // A cancelled task stops the agent: the person switched the provider or turned it off.
        return try await withTaskCancellationHandler {
            // The wait for output blocks, so it has a thread of its own and not one of the task pool.
            try await withCheckedThrowingContinuation { done in
                let thread = Thread { done.resume(with: Result { try Self.runBlocking(command, check: check, limit: limit, stop: stop) }) }
                thread.name = "annotate.agent-run"
                thread.start()
            }
        } onCancel: {
            stop.raise()
        }
    }

    /// Tells the run on its thread to stop.
    private final class StopSign: @unchecked Sendable {
        private let lock = NSLock()
        private var raised = false
        var isRaised: Bool { lock.lock(); defer { lock.unlock() }; return raised }
        func raise() { lock.lock(); raised = true; lock.unlock() }
    }

    /// Ends the process: first politely, and after `grace` seconds for sure. An agent that
    /// ignores the polite stop must not go on after the person switched the provider.
    /// It does not wait: the run ends at once, and the hard stop follows on its own.
    static func end(_ p: Process, grace: TimeInterval = 1) {
        guard p.isRunning else { return }
        p.terminate()
        let pid = p.processIdentifier
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) {
            if p.isRunning, p.processIdentifier == pid { kill(pid, SIGKILL) }
        }
    }

    private static func runBlocking(_ command: IsolatedCommand, check: AgentStreamCheck, limit: TimeInterval,
                                    stop sign: StopSign) throws -> Answer {
        if sign.isRaised { throw CancellationError() }
        let errURL = command.directory.appendingPathComponent("stderr.txt")
        _ = FileManager.default.createFile(atPath: errURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let p = Process()
        p.executableURL = command.executable
        p.arguments = command.arguments
        p.currentDirectoryURL = command.directory
        p.environment = command.environment
        p.standardInput = try FileHandle(forReadingFrom: command.input)
        let out = Pipe()
        p.standardOutput = out
        p.standardError = try FileHandle(forWritingTo: errURL)
        try p.run()

        // Read each line when it comes. The loop looks at the clock between reads, so a
        // silent agent, or a child of it that keeps the pipe open, cannot hold the run.
        var check = check
        var rest = Data()
        let fd = out.fileHandleForReading.fileDescriptor
        let deadline = Date().addingTimeInterval(limit)
        var buffer = [UInt8](repeating: 0, count: 16_384)
        func stop(_ failure: Failure) -> Failure {
            Self.end(p)
            return failure
        }
        reading: while true {
            if sign.isRaised {
                Self.end(p)
                throw CancellationError()
            }
            if Date() > deadline { throw stop(.timeout) }
            var waiter = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&waiter, 1, 100)
            if ready == 0 { continue }
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            let count = read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            rest.append(contentsOf: buffer[0..<count])
            while let end = rest.firstIndex(of: 0x0A) {
                let line = String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
                rest.removeSubrange(rest.startIndex...end)
                do { try check.read(line: line) } catch let v as AgentStreamCheck.Violation { throw stop(.violation(v)) }
            }
        }
        if !rest.isEmpty {
            do { try check.read(line: String(decoding: rest, as: UTF8.self)) } catch let v as AgentStreamCheck.Violation { throw stop(.violation(v)) }
        }
        // The output ended. The process ends with it, or it gets a short time to do so.
        while p.isRunning {
            if Date() > deadline { throw stop(.timeout) }
            Thread.sleep(forTimeInterval: 0.02)
        }

        let err = String(decoding: (try? Data(contentsOf: errURL)) ?? Data(), as: UTF8.self)
        if p.terminationStatus != 0 {
            if saysUnknownOption(err) { throw Failure.tooOld(command.agent) }
            if let failure = check.failure { throw Failure.agent(failure) }
            throw Failure.exit(p.terminationStatus, String(err.suffix(400)).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        do { try check.end() } catch let v as AgentStreamCheck.Violation { throw Failure.violation(v) }
        if let failure = check.failure { throw Failure.agent(failure) }

        var answer = Answer(structured: check.structured, text: check.text)
        if let file = command.answerFile, let last = try? String(contentsOf: file, encoding: .utf8), !last.isEmpty {
            answer.text = last
            if answer.structured == nil { answer.structured = JSONValue.parse(last) }
        }
        guard answer.structured != nil || answer.text != nil else { throw Failure.noAnswer }
        return answer
    }
}
