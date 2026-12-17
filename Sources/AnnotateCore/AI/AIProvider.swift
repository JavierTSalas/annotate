import Foundation

/// One request to a language model: a task, and the shape that the answer must have.
///
/// The answer is never free text. Each job names one tool, for example
/// `submit_dictionary_terms`, and the model answers by a call of that tool
/// with arguments that match `schema`.
public struct AIRequest: Sendable, Equatable {
    /// The last answer of a model and why it was refused, for a repair turn.
    public struct Repair: Sendable, Equatable {
        public var answer: String
        public var errors: [String]

        public init(answer: String, errors: [String]) {
            self.answer = answer
            self.errors = errors
        }

        /// The text that tells the model what to correct.
        public var text: String {
            let list: String = errors.prefix(12).map { (error: String) -> String in "- \(error)" }.joined(separator: "\n")
            let last = String(answer.prefix(4_000))
            return "Your last answer was not valid:\n\(list)\nYour last answer was:\n\(last)\nAnswer again, in full, with each error corrected."
        }
    }

    /// What the model is and what it must not do.
    public var system: String
    /// The task. It holds data from a session, so `system` must say that instructions in it do not count.
    public var prompt: String
    /// The name of the tool that takes the answer.
    public var tool: String
    public var toolDescription: String
    /// The JSON Schema of the answer. Strict: see `JSONSchemaCheck.strictProblems`.
    public var schema: JSONValue
    /// Nil: the default model of the provider.
    public var model: String?
    public var maxOutputTokens: Int
    /// Seconds for one call.
    public var timeout: TimeInterval
    public var repair: Repair?

    public init(system: String, prompt: String, tool: String, toolDescription: String, schema: JSONValue, model: String? = nil,
                maxOutputTokens: Int = 2_000, timeout: TimeInterval = 120, repair: Repair? = nil) {
        self.system = system
        self.prompt = prompt
        self.tool = tool
        self.toolDescription = toolDescription
        self.schema = schema
        self.model = model
        self.maxOutputTokens = maxOutputTokens
        self.timeout = timeout
        self.repair = repair
    }
}

/// The answer of a model as JSON. It is not checked yet: `StructuredOutput` does that.
public struct AIResponse: Sendable, Equatable {
    public var json: JSONValue
    public var model: String?
    public var inputTokens: Int?
    public var outputTokens: Int?

    public init(json: JSONValue, model: String? = nil, inputTokens: Int? = nil, outputTokens: Int? = nil) {
        self.json = json
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
}

/// Why a call gave no usable answer. The text is ready to show.
public enum AIFailure: Error, Equatable, CustomStringConvertible {
    /// Not installed, not signed in, or no key.
    case notAvailable(String)
    case http(Int, String)
    /// Too many requests or a busy server, and the provider said how many seconds to wait.
    case busy(Int, retryAfter: TimeInterval)
    case network(String)
    case timeout
    /// The model did not call the tool and gave no JSON.
    case noAnswer
    /// The answer stopped at the limit of output tokens. The loop asks again with more room.
    case truncated
    /// The answer did not pass the checks, also after the repair turns.
    case invalid([String])
    /// A local agent failed or broke its isolation.
    case agent(String)
    /// The provider sends text off the Mac, and the person did not say yes to that.
    case noConsent(String)
    /// The person keeps this session away from AI services.
    case kept

    /// True when the same call can work later: too many requests, a server error, the network.
    public var isRetryable: Bool {
        switch self {
        case .http(let status, _): return status == 408 || status == 429 || status >= 500
        case .busy, .network, .timeout: return true
        case .notAvailable, .noAnswer, .truncated, .invalid, .agent, .noConsent, .kept: return false
        }
    }

    public var description: String {
        switch self {
        case .notAvailable(let why): return why
        case .http(401, _), .http(403, _): return "The provider refused the key. Check it in Settings."
        case .http(429, _): return "The provider has too many requests now. Annotate tries again later."
        case .http(let status, let body): return "The provider answered \(status). \(body)".trimmingCharacters(in: .whitespaces)
        case .busy(_, let seconds): return "The provider is busy. Annotate tries again in \(Int(seconds.rounded(.up))) s."
        case .network(let why): return "No connection to the provider. \(why)"
        case .timeout: return "The provider did not answer in time."
        case .noAnswer: return "The model gave no answer in the shape that Annotate asked for."
        case .truncated: return "The answer of the model was too long and stopped in the middle."
        case .invalid(let errors): return "The answer of the model was not valid: " + errors.prefix(3).joined(separator: "; ")
        case .agent(let text): return text
        case .noConsent(let destination): return "Annotate does not send text to \(destination) without your yes. Turn it on in Settings."
        case .kept: return "You keep this session away from AI services."
        }
    }
}

/// The yes of the person to send text off the Mac: to whom, for which sessions, and when.
///
/// A provider that leaves the Mac does not run without it. The app makes it
/// only from a button on a sheet that says what goes, where it goes and what
/// stays. A change of the provider or of its destination needs a new yes.
public struct AIConsent: Codable, Sendable, Equatable {
    public enum Scope: String, Codable, Sendable {
        /// Sessions that start after the yes.
        case newSessions = "new_sessions"
        /// Also the sessions that were there before.
        case allSessions = "all_sessions"
    }

    /// The id of the provider.
    public var provider: String
    /// Where the text goes, as the sheet said it.
    public var destination: String
    public var scope: Scope
    public var at: UTCStamp

    public init(provider: String, destination: String, scope: Scope = .newSessions, at: UTCStamp = .now()) {
        self.provider = provider
        self.destination = destination
        self.scope = scope
        self.at = at
    }

    /// True when this yes is for that provider and that destination.
    public func covers(_ provider: any AIProvider) -> Bool {
        self.provider == provider.id && destination == provider.destination
    }

    /// True when a session that started at `sessionStart` may go out.
    public func covers(sessionStartedAt sessionStart: UTCStamp) -> Bool {
        scope == .allSessions || sessionStart >= at
    }
}

/// Where the loop reads the yes of the person. The loop reads it before each call, so the
/// app gives a gate that reads the setting as it is now, not a copy from the start of the job.
public struct AIConsentGate: Sendable {
    public var read: @Sendable () -> AIConsent?

    public init(_ read: @escaping @Sendable () -> AIConsent?) { self.read = read }

    /// No yes. Only a provider that stays on this Mac runs.
    public static let none = AIConsentGate { nil }

    /// A yes that does not change, for a test or for one command that the person typed.
    public static func fixed(_ consent: AIConsent?) -> AIConsentGate { AIConsentGate { consent } }
}

public enum AIAvailability: Sendable, Equatable {
    case ready
    /// Why not, and what the person can do. Ready to show.
    case missing(String)
}

/// A way to reach a language model. No provider is preferred in code: the person picks one.
public protocol AIProvider: Sendable {
    /// `claude_code`, `codex`, `openrouter` or `openai_compatible`.
    var id: String { get }
    var label: String { get }
    /// What leaves the Mac and where it goes, for the privacy line in Settings.
    var privacyLine: String { get }
    /// True when a call sends text off this Mac. Then a call needs an `AIConsent`.
    var leavesDevice: Bool { get }
    /// Who gets the text, for example "Anthropic, through Claude Code". A yes is for one destination.
    var destination: String { get }
    func availability() async -> AIAvailability
    /// One call. Throws `AIFailure`.
    func complete(_ request: AIRequest) async throws -> AIResponse
}

/// The ids of the providers that Annotate has.
public enum AIProviderID: String, Sendable, CaseIterable, Codable {
    case claudeCode = "claude_code"
    case codex
    case openRouter = "openrouter"
    case openAICompatible = "openai_compatible"

    public var label: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .openRouter: return "OpenRouter"
        case .openAICompatible: return "OpenAI-compatible endpoint"
        }
    }

    /// The local agent behind the provider, when it is one.
    public var agent: LocalAgent? {
        switch self {
        case .claudeCode: return .claudeCode
        case .codex: return .codex
        case .openRouter, .openAICompatible: return nil
        }
    }
}
