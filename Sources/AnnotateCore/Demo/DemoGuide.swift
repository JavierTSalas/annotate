import Foundation

/// The four steps of the agent guide on the demo session: look, connect, ask, watch.
///
/// Pure state: the app feeds it clicks, the connection state and the
/// `DemoProgress` of the files, and draws what it says. Every step can be
/// skipped and none of them blocks.
public struct DemoGuide: Sendable, Equatable {
    public enum Step: Int, Sendable, CaseIterable, Comparable {
        case look, connect, ask, watch

        public static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }

        public var title: String {
            switch self {
            case .look: return "This is a meeting with ink. Click a moment."
            case .connect: return "Connect your agent"
            case .ask: return "Ask it to review the meeting"
            case .watch: return "Watch it work"
            }
        }

        public var short: String {
            switch self {
            case .look: return "Look"
            case .connect: return "Connect"
            case .ask: return "Ask"
            case .watch: return "Watch"
            }
        }
    }

    /// One calm line when nothing arrives, with what to do.
    public enum Hint: Sendable, Equatable {
        case notConnected
        case permission
        case runFailed(String)

        public var text: String {
            switch self {
            case .notConnected: return "Nothing yet. Is your agent connected? Ask it: “Which Annotate tools do you have?”"
            case .permission: return "Nothing yet. Your agent may be asking for permission in its own window."
            case .runFailed(let line): return "The run stopped: \(line)"
            }
        }
    }

    /// The step on show.
    public var step: Step = .look
    /// The person clicked a moment of the demo.
    public var looked = false
    /// An agent is connected, or Annotate can run one.
    public var connected = false
    /// When the person copied the prompt or pressed "Run it for me".
    public var askedAt: Date?
    public var progress = DemoProgress()
    /// The last line of a run that Annotate started and that failed.
    public var runFailure: String?

    /// Seconds without any sign of the agent before the hint shows.
    public static let hintAfter: TimeInterval = 45

    public init() {}

    public func isDone(_ s: Step) -> Bool {
        switch s {
        case .look: return looked
        case .connect: return connected
        case .ask: return askedAt != nil || !progress.done.isEmpty
        case .watch: return progress.isComplete
        }
    }

    public var isComplete: Bool { progress.isComplete }

    /// A click on a moment. The guide goes on when it showed the first step.
    public mutating func didLook() {
        looked = true
        if step == .look { step = .connect }
    }

    public mutating func setConnected(_ on: Bool) {
        connected = on
    }

    /// Copy or Run. The guide shows the checks.
    public mutating func didAsk(at now: Date = Date()) {
        askedAt = now
        runFailure = nil
        step = .watch
    }

    /// New state of the files. An agent that started without the guide moves it to the checks.
    /// Returns true when this update completed the demo.
    @discardableResult
    public mutating func update(_ p: DemoProgress) -> Bool {
        let was = progress.isComplete
        progress = p
        if !p.done.isEmpty && step < .watch { step = .watch }
        return !was && p.isComplete
    }

    public mutating func go(_ s: Step) { step = s }
    public mutating func next() { step = Step(rawValue: min(step.rawValue + 1, Step.watch.rawValue)) ?? .watch }

    /// The hint for this moment, or nil. A failed run shows at once; the others wait 45 s.
    public func hint(now: Date = Date()) -> Hint? {
        guard !progress.isComplete else { return nil }
        if let runFailure { return .runFailed(runFailure) }
        guard let askedAt, now.timeIntervalSince(askedAt) >= Self.hintAfter, progress.done.isEmpty else { return nil }
        return connected ? .permission : .notConnected
    }
}

/// How an MCP client name reads for a person: `claude-code` is "Claude Code".
public enum AgentNames {
    public static func label(_ client: String?) -> String {
        guard let raw = client?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return "Your agent" }
        let known: [String: String] = [
            "claude-code": "Claude Code", "claude_code": "Claude Code", "claude-ai": "Claude", "claude": "Claude",
            "codex": "Codex", "codex-mcp-client": "Codex", "cursor": "Cursor", "cursor-vscode": "Cursor",
            "visual studio code": "VS Code", "vscode": "VS Code", "me": "You",
        ]
        if let name = known[raw.lowercased()] { return name }
        return raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// The live line of a run: "Claude Code · reading moment 3…".
    public static func activityLine(agent: String?, tool: String?, moment: Int? = nil) -> String {
        let who = label(agent)
        guard let tool else { return "\(who) · starting…" }
        let what: String
        switch tool {
        case "read_moment", "read_frame":
            what = moment.map { "reading moment \($0)" } ?? "looking at a screen"
        case "list_sessions", "read_session", "list_moments": what = "opening the meeting"
        case "read_transcript", "read_timeline": what = "reading the transcript"
        case "read_work", "list_action_items": what = "reading the action items"
        case "add_action_item": what = "adding an action item"
        case "update_action_item": what = "updating an action item"
        case "set_summary": what = "writing the summary"
        case "read_dictionary": what = "reading the dictionary"
        case "add_dictionary_term", "update_dictionary_term": what = "adding a word to the dictionary"
        case "correct_transcript": what = "fixing the transcript"
        case "log_work": what = "writing the work log"
        default: what = tool.replacingOccurrences(of: "_", with: " ")
        }
        return "\(who) · \(what)…"
    }
}
