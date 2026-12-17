import Foundation

/// One line that says what an agent does now: "Claude Code · reading moment 3…".
///
/// The words come from the activity that the MCP server notes for each tool
/// call. The line holds the name of the agent and of the tool, never content.
public enum AgentLiveLine {
    /// A call that is older than this is not work in progress.
    public static let freshSeconds: Double = 30
    /// The phrase for a tool that this version does not know.
    public static let fallback = "working"
    /// The label when the agent gave no name.
    public static let unknownAgent = "An agent"

    /// The line for the last call on a session. Nil when that call is older than 30 s.
    public static func line(activity: AgentActivity, session: String, now: Date) -> String? {
        guard let entry = latest(activity: activity, session: session, now: now) else { return nil }
        let who = label(client: entry.client)
        let what = phrase(tool: entry.tool, argumentHint: entry.hint)
        return "\(who) \u{B7} \(what)\u{2026}"
    }

    /// True while a call on the session is fresher than 30 s.
    public static func isWorking(activity: AgentActivity, session: String, now: Date) -> Bool {
        latest(activity: activity, session: session, now: now) != nil
    }

    /// The words for the review header: "Claude Code is working…". Nil when no call is fresh.
    public static func header(activity: AgentActivity, session: String, now: Date) -> String? {
        guard let entry = latest(activity: activity, session: session, now: now) else { return nil }
        return "\(label(client: entry.client)) is working\u{2026}"
    }

    /// The last call on the session, when it is fresh.
    static func latest(activity: AgentActivity, session: String, now: Date) -> AgentActivity.Entry? {
        guard let noted = activity.sessions[session] else { return nil }
        var last = noted.lastRead
        if let write = noted.lastWrite {
            if let read = last {
                if write.at >= read.at { last = write }
            } else {
                last = write
            }
        }
        guard let entry = last else { return nil }
        // A time far in the future is a wrong clock, not work in progress.
        let age = abs(now.timeIntervalSince(entry.at.date))
        return age <= freshSeconds ? entry : nil
    }

    /// What a tool call does, in a few words that start with a small letter.
    /// - Parameter argumentHint: the number of the moment for `read_moment`, when the server noted it.
    public static func phrase(tool: String, argumentHint: String?) -> String {
        switch name(of: tool) {
        case "list_sessions": return "looking at the list of meetings"
        case "read_session": return "reading the meeting"
        case "list_moments": return "listing the moments"
        case "read_moment":
            if let number = momentNumber(argumentHint) { return "reading moment \(number)" }
            return "reading a moment"
        case "read_transcript": return "reading the transcript"
        case "read_timeline": return "reading the timeline"
        case "read_frame": return "looking at a frame"
        case "read_work": return "reading the work"
        case "list_action_items": return "checking the action items"
        case "add_action_item": return "adding an action item"
        case "update_action_item": return "updating an action item"
        case "log_work": return "writing in the work log"
        case "set_summary": return "writing the summary"
        case "read_dictionary": return "reading the dictionary"
        case "add_dictionary_term": return "adding a word to the dictionary"
        case "update_dictionary_term": return "updating the dictionary"
        case "correct_transcript": return "correcting the transcript"
        default: return fallback
        }
    }

    /// The name of the tool without the prefix that some agents add: `mcp__annotate__read_moment`.
    static func name(of tool: String) -> String {
        guard tool.hasPrefix("mcp__"), let range = tool.range(of: "__", options: .backwards) else { return tool }
        return String(tool[range.upperBound...])
    }

    /// A moment number from 1 to 9999. Other text does not go into the line.
    static func momentNumber(_ hint: String?) -> Int? {
        guard let hint, hint.count <= 4, let number = Int(hint), number >= 1 else { return nil }
        return number
    }

    /// The client names that agents give in the MCP handshake, and the names that people know.
    static let known: [(part: String, label: String)] = [
        ("claude-code", "Claude Code"), ("claude code", "Claude Code"), ("claude_code", "Claude Code"),
        ("codex", "Codex"), ("cursor", "Cursor"),
        ("visual studio code", "VS Code"), ("vscode", "VS Code"), ("vs code", "VS Code"),
        ("claude", "Claude"),
    ]

    /// The name of an agent as people know it, from its client name: `claude-code` gives "Claude Code".
    public static func label(client: String?) -> String {
        let raw = (client ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return unknownAgent }
        let lower = raw.lowercased()
        for entry in known where lower.contains(entry.part) { return entry.label }
        return tidy(raw)
    }

    /// A name that Annotate does not know, made fit to show: words with a capital, no marks, not long.
    static func tidy(_ raw: String) -> String {
        var words: [String] = []
        var word = ""
        for character in raw {
            if character.isLetter || character.isNumber || character == "." {
                word.append(character)
            } else if !word.isEmpty {
                words.append(word)
                word = ""
            }
        }
        if !word.isEmpty { words.append(word) }
        var parts: [String] = []
        for word in words.prefix(4) {
            parts.append(word.prefix(1).uppercased() + word.dropFirst())
        }
        let name = String(parts.joined(separator: " ").prefix(32))
        return name.isEmpty ? unknownAgent : name
    }
}
