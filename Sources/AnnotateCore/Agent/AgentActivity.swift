import Foundation

/// `agent-activity.json`: which agent read or wrote which session, and when.
///
/// The MCP server writes it. The app reads it to show "Claude Code is
/// reading…", and the agent demo reads it to see that an agent opened the
/// demo. It holds names of sessions and tools, never content.
public struct AgentActivity: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var at: UTCStamp
        /// The client name from the MCP handshake, for example `claude-code`.
        public var client: String?
        public var tool: String
    }

    public struct Session: Codable, Sendable, Equatable {
        public var lastRead: Entry?
        public var lastWrite: Entry?
        public var reads = 0
        public var writes = 0
    }

    /// By session folder name.
    public var sessions: [String: Session] = [:]

    public init() {}
}

/// Reads and writes `agent-activity.json`. A lost note does no harm, so there is no lock.
public struct AgentActivityLog: Sendable {
    public let url: URL
    static let maxSessions = 200

    public init(url: URL = AgentActivityLog.defaultURL) {
        self.url = url
    }

    /// `<support>/agent-activity.json`. `ANNOTATE_SUPPORT_DIR` overrides the support folder.
    public static var defaultURL: URL {
        DictionaryStore.defaultURL.deletingLastPathComponent().appendingPathComponent("agent-activity.json")
    }

    public func load() -> AgentActivity {
        guard let data = try? Data(contentsOf: url),
              let activity = try? AnnotateJSON.decoder().decode(AgentActivity.self, from: data) else { return AgentActivity() }
        return activity
    }

    public func note(session: String, tool: String, client: String?, wrote: Bool, now: UTCStamp = .now()) {
        var activity = load()
        var s = activity.sessions[session] ?? .init()
        let entry = AgentActivity.Entry(at: now, client: client, tool: tool)
        if wrote {
            s.lastWrite = entry
            s.writes += 1
        } else {
            s.lastRead = entry
            s.reads += 1
        }
        activity.sessions[session] = s
        if activity.sessions.count > Self.maxSessions {
            func last(_ s: AgentActivity.Session) -> UTCStamp { max(s.lastRead?.at ?? now, s.lastWrite?.at ?? now) }
            let keep = activity.sessions.sorted { last($0.value) > last($1.value) }.prefix(Self.maxSessions)
            activity.sessions = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? AnnotateJSON.encoder().encode(activity).write(to: url, options: .atomic)
    }

    /// Forgets a session, for example when the demo is reset.
    public func clear(session: String) {
        var activity = load()
        guard activity.sessions.removeValue(forKey: session) != nil else { return }
        try? AnnotateJSON.encoder().encode(activity).write(to: url, options: .atomic)
    }
}
