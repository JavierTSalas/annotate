import Foundation

/// The "yes" of the person that text may leave this Mac: to whom, for which sessions, and when.
///
/// No text goes to an AI service without one. The app asks with the facts on screen. "Off"
/// and "On this Mac" need none, and a change to them takes the yes back.
public struct TextConsent: Codable, Sendable, Equatable {
    public enum Scope: String, Codable, Sendable, CaseIterable {
        /// Sessions that start after the yes.
        case newSessions = "new_sessions"
        /// Every session, the older ones too.
        case allSessions = "all_sessions"
    }

    /// Who runs the model, for example `claude_code`.
    public var provider: String
    /// Where the text goes, for example "Anthropic".
    public var destination: String
    public var scope: Scope
    public var givenAt: UTCStamp

    public init(provider: String, destination: String, scope: Scope, givenAt: UTCStamp = .now()) {
        self.provider = provider
        self.destination = destination
        self.scope = scope
        self.givenAt = givenAt
    }

    /// True when the text of a session that started at `startedAt` may go to `provider`.
    public func covers(provider: String, startedAt: UTCStamp) -> Bool {
        provider == self.provider && (scope == .allSessions || startedAt >= givenAt)
    }
}

/// A mark in a session folder: no AI service gets the text of this session.
///
/// The file is `.annotate-no-ai.json`. It is hidden, so Drive sync never uploads it.
/// The mark is about AI services only. Drive sync has its own setting.
public enum SessionPrivacy {
    public static let fileName = ".annotate-no-ai.json"

    private struct Mark: Codable { var noAI: Bool; var at: UTCStamp }

    /// Any file there counts, also one that cannot be read: in doubt, nothing is sent.
    public static func isMarked(folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(fileName).path)
    }

    public static func set(_ on: Bool, folder: URL) throws {
        let url = folder.appendingPathComponent(fileName)
        if on {
            try AnnotateJSON.encoder().encode(Mark(noAI: true, at: .now())).write(to: url, options: .atomic)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
