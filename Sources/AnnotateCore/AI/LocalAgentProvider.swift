import Foundation

/// Finds the executable of a local agent. A Mac app does not get the shell
/// PATH, so the usual install places are in the list too.
public enum LocalAgentLocator {
    /// `ANNOTATE_CLAUDE_PATH` and `ANNOTATE_CODEX_PATH` name the executable directly.
    static func override(_ agent: LocalAgent) -> String { agent == .claudeCode ? "ANNOTATE_CLAUDE_PATH" : "ANNOTATE_CODEX_PATH" }

    /// `systemFolders` false leaves out /opt/homebrew/bin and /usr/local/bin: a test home sees only its own files.
    public static func candidates(_ agent: LocalAgent, env: [String: String], home: URL, systemFolders: Bool = true) -> [URL] {
        if agent == .claudeCode { return ClaudeLocator.candidates(env: env, home: home, systemFolders: systemFolders) }
        var out: [URL] = []
        if let path = env[override(agent)], !path.isEmpty {
            out.append(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        }
        let name = agent.command
        for dir in (env["PATH"] ?? "").split(separator: ":") {
            out.append(URL(fileURLWithPath: String(dir)).appendingPathComponent(name))
        }
        for rel in [".local/bin", ".npm-global/bin", ".bun/bin", ".volta/bin", ".cargo/bin"] {
            out.append(home.appendingPathComponent(rel).appendingPathComponent(name))
        }
        if systemFolders {
            out += ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
        }
        return out
    }

    public static func find(_ agent: LocalAgent, env: [String: String] = ProcessInfo.processInfo.environment,
                            home: URL = FileManager.default.homeDirectoryForCurrentUser, systemFolders: Bool = true) -> URL? {
        candidates(agent, env: env, home: home, systemFolders: systemFolders).first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

/// Claude Code or Codex as a provider. Each call is one run in the controlled
/// context (`AgentContext`): the agent gets the text of the request and nothing else.
public struct LocalAgentProvider: AIProvider {
    public let agent: LocalAgent
    public var id: String { agent.rawValue }
    public var label: String { agent.label }
    public var defaultModel: String?
    public var locate: @Sendable () -> URL?
    public var environment: @Sendable () -> [String: String]

    public init(_ agent: LocalAgent, defaultModel: String? = nil,
                locate: (@Sendable () -> URL?)? = nil,
                environment: @escaping @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment }) {
        self.agent = agent
        self.defaultModel = defaultModel
        self.locate = locate ?? { LocalAgentLocator.find(agent) }
        self.environment = environment
    }

    public var leavesDevice: Bool { true }

    public var destination: String { (agent == .claudeCode ? "Anthropic" : "OpenAI") + ", through \(label)" }

    public var privacyLine: String {
        let maker = agent == .claudeCode ? "Anthropic" : "OpenAI"
        return "The text of a session (words, names, window titles) goes to \(maker) through \(label), with your sign-in. No audio and no video. "
            + "\(label) runs apart from your setup: no tools, no hooks, no memory."
    }

    public func availability() async -> AIAvailability {
        locate() == nil ? .missing("\(label) is not on this Mac. Install it, or pick another provider.") : .ready
    }

    public func complete(_ request: AIRequest) async throws -> AIResponse {
        guard let executable = locate() else {
            throw AIFailure.notAvailable("\(label) is not on this Mac. Install it, or pick another provider.")
        }
        let env = environment()
        let context: AgentContext
        do { context = try AgentContext.make(env: env) } catch { throw AIFailure.agent("Annotate could not make the folder of the run. \(error.localizedDescription)") }
        defer { context.close() }

        var prompt = request.prompt
        if let repair = request.repair { prompt += "\n\n" + repair.text }
        let job = AgentJob(system: request.system + "\nAnswer with JSON that matches the schema, and with nothing else.",
                           prompt: prompt, schema: request.schema.text(), model: request.model ?? defaultModel)
        do {
            let command = try LocalAgentIsolation.command(for: agent, executable: executable, job: job, in: context, env: env)
            let answer = try await LocalAgentRunner(timeout: request.timeout)
                .run(command, check: AgentStreamCheck(agent: agent, context: context))
            guard let json = answer.structured ?? answer.text.flatMap(AIText.json(in:)) else { throw AIFailure.noAnswer }
            return AIResponse(json: json, model: job.model)
        } catch let failure as LocalAgentRunner.Failure {
            switch failure {
            case .timeout: throw AIFailure.timeout
            case .noAnswer: throw AIFailure.noAnswer
            case .tooOld: throw AIFailure.notAvailable(failure.description)
            case .exit, .violation, .agent: throw AIFailure.agent(failure.description)
            }
        } catch let failure as AIFailure {
            throw failure
        } catch {
            throw AIFailure.agent("\(label) did not start. \(error.localizedDescription)")
        }
    }
}

/// Makes the provider that the person picked.
public enum AIProviders {
    /// - Parameters:
    ///   - key: reads the key of an HTTP provider, for example from the Keychain. It is never stored here.
    ///   - endpoint: the base URL of an OpenAI-compatible endpoint.
    public static func make(_ id: AIProviderID, model: String?, endpoint: URL? = nil,
                            key: @escaping @Sendable () -> String? = { nil },
                            transport: any AITransport = URLSessionTransport()) -> (any AIProvider)? {
        switch id {
        case .claudeCode: return LocalAgentProvider(.claudeCode, defaultModel: model)
        case .codex: return LocalAgentProvider(.codex, defaultModel: model)
        case .openRouter: return OpenAICompatibleProvider.openRouter(model: model, key: key, transport: transport)
        case .openAICompatible:
            guard let endpoint else { return nil }
            return OpenAICompatibleProvider(.openAICompatible, baseURL: endpoint, defaultModel: model, key: key, transport: transport)
        }
    }

    /// The local agents that are on this Mac, for the first run: the person picks, no provider is preferred.
    public static func installedAgents(env: [String: String] = ProcessInfo.processInfo.environment,
                                       home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [LocalAgent] {
        LocalAgent.allCases.filter { LocalAgentLocator.find($0, env: env, home: home) != nil }
    }
}
