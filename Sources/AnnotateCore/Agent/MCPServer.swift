import Foundation

/// A Model Context Protocol server over stdio.
///
/// Transport: one JSON-RPC 2.0 message per line on stdin and stdout.
/// Nothing else is printed on stdout.
///
/// Read tools: `list_sessions`, `read_session`, `list_moments`, `read_moment`
/// (with the screenshot as an image), `read_transcript`, `read_timeline`,
/// `read_frame` (macOS), `read_work`, `list_action_items`, `read_dictionary`.
///
/// Work tools write only `work.json` and `WORK.md` in a session folder:
/// `add_action_item`, `update_action_item`, `log_work`, `set_summary`.
///
/// The summary that the app wrote for the person can list follow-ups. An agent sees them
/// as `F1`, `F2`, … and settles one with `update_action_item`, a status and the link of
/// its fix. See `FollowUp`.
///
/// Dictionary tools, when the server has a dictionary: `add_dictionary_term`
/// and `update_dictionary_term` write `dictionary.json`. `correct_transcript`
/// fixes one place of a transcript, keeps the original text, and teaches the
/// dictionary the pair. What an agent writes with the work tools teaches the
/// dictionary too.
///
/// Pass `readOnly` to leave every writing tool out.
public final class MCPServer: Sendable {
    public static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    public let root: URL

    /// The one session that this server serves, when it serves one only.

    let only: String?
    public let scaler: ImageScaling
    public let maxImageEdge: Int
    public let readOnly: Bool
    public let frames: FrameExtracting?
    /// The smart dictionary. Nil: no dictionary tools, and work teaches nothing.
    public let dictionary: DictionaryStore?
    /// Where the server notes which agent read or wrote which session. Nil: no notes.
    public let activity: AgentActivityLog?
    /// A lexicon for the words of agent text, for example the spelling checker of macOS.
    public let isKnownWord: (@Sendable (String) -> Bool)?
    /// The client name from `initialize`, recorded as the author of work entries.
    private let client = ClientName()

    /// - Parameter only: the folder name of the one session that this server serves. Nil: each session of `root`.
    ///   The demo run of the agent guide uses it, so that the agent sees the demo and no real session.
    public init(root: URL, scaler: ImageScaling = NoImageScaling(), maxImageEdge: Int = 1568,
                readOnly: Bool = false, frames: FrameExtracting? = nil, dictionary: DictionaryStore? = nil,
                activity: AgentActivityLog? = nil, isKnownWord: (@Sendable (String) -> Bool)? = nil, only: String? = nil) {
        self.only = only
        self.root = root
        self.scaler = scaler
        self.maxImageEdge = maxImageEdge
        self.readOnly = readOnly
        self.frames = frames
        self.dictionary = dictionary
        self.activity = activity
        self.isKnownWord = isKnownWord
    }

    private final class ClientName: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        func set(_ v: String?) { lock.lock(); value = v; lock.unlock() }
        func get() -> String? { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// The tools this server offers.
    public var tools: [JSONValue] {
        var list = Self.readTools
        if dictionary != nil { list += Self.dictionaryReadTools }
        if !readOnly {
            list += Self.writeTools
            if dictionary != nil { list += Self.dictionaryWriteTools }
        }
        return list
    }

    /// What `initialize` tells the agent, for the tools this server has.
    var instructionText: String {
        var parts = [Self.instructions, TranscriptFixer.caution]
        if !readOnly { parts.append(Self.workInstructions) }
        if dictionary != nil { parts.append(readOnly ? Self.dictionaryReadInstructions : Self.dictionaryInstructions) }
        return parts.joined(separator: "\n")
    }

    /// Reads lines until end of input. Each reply is one line, flushed at once.
    public func run(readLine: () -> String? = { Swift.readLine(strippingNewline: true) },
                    write: (String) -> Void = { line in
                        FileHandle.standardOutput.write(Data((line + "\n").utf8))
                    }) {
        while let line = readLine() {
            if let reply = handle(line) { write(reply) }
        }
    }

    /// Handles one message. Returns the reply line, or nil for a notification.
    public func handle(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let msg = JSONValue.parse(trimmed) else {
            return reply(id: .null, error: (-32700, "Parse error"))
        }
        if case .array(let batch) = msg {
            let replies = batch.compactMap { respond(to: $0) }
            return replies.isEmpty ? nil : JSONValue.array(replies).text()
        }
        return respond(to: msg)?.text()
    }

    // MARK: JSON-RPC

    private func respond(to msg: JSONValue) -> JSONValue? {
        guard case .object = msg, let method = msg["method"]?.stringValue else {
            return errorObject(id: msg["id"] ?? .null, code: -32600, message: "Invalid request")
        }
        guard let id = msg["id"], !id.isNull else { return nil } // notification
        let params = msg["params"] ?? [:]
        switch method {
        case "initialize":
            client.set(params["clientInfo"]?["name"]?.stringValue)
            let asked = params["protocolVersion"]?.stringValue ?? ""
            let version = Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0]
            return result(id: id, [
                "protocolVersion": .string(version),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "annotate", "title": "Annotate", "version": .string(AnnotateVersion.current)],
                "instructions": .string(instructionText),
            ])
        case "ping":
            return result(id: id, [:])
        case "tools/list":
            return result(id: id, ["tools": .array(tools)])
        case "tools/call":
            guard let name = params["name"]?.stringValue else {
                return errorObject(id: id, code: -32602, message: "tools/call needs a tool name")
            }
            guard tools.contains(where: { $0["name"]?.stringValue == name }) else {
                return errorObject(id: id, code: -32602, message: "Unknown tool: \(name)")
            }
            return result(id: id, call(name, params["arguments"] ?? [:]))
        default:
            return errorObject(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func result(id: JSONValue, _ value: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "result": value]
    }

    private func errorObject(id: JSONValue, code: Int, message: String) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]]
    }

    private func reply(id: JSONValue, error: (Int, String)) -> String {
        errorObject(id: id, code: error.0, message: error.1).text()
    }

    // MARK: Tools

    static let instructions = """
    Annotate records meetings with on-screen ink. A session has moments (a burst of drawing, \
    with a screenshot at the last pen-up), a recording and a transcript. All times are UTC. \
    Start with list_sessions, then read_session. To answer "what was drawn at 04:52 and what was said", \
    call read_moment with moment "04:52". Times accept UTC (2026-12-17T04:52:13Z), a clock time on the \
    session day (04:52), or a video offset (+00:03:14). read_timeline gives the session minute by minute.
    """

    static let workInstructions = """
    Track work in the session with the work tools. They write only work.json and WORK.md in the session folder. \
    1. read_timeline, then read_moment or read_frame for each screen. \
    2. add_action_item for each thing to fix or follow up: one item per issue, with the time or moment, \
    the screen (app, window, url, screen_name) and lowercase themes to group by. \
    3. update_action_item to set status (open, in_progress, done, wont_do) and add a note on what changed. \
    4. log_work for each piece of work (worked_on, fix with a link, note). \
    5. set_summary at the end: what was covered, what was done, what is left. \
    read_work and list_action_items (group_by screen, theme, status or minute) show the state for the next agent. \
    The summary that Annotate wrote for the person can list follow-ups: F1, F2, and so on. list_action_items \
    shows them. When you did one, call update_action_item with id F1, status done, a note on what you did, and \
    link with the commit or pull request. The person then sees it as done in Annotate, with that link.
    """

    static let dictionaryReadInstructions = """
    read_dictionary lists the names and technical words that Annotate knows for this person, with what the \
    recognizer wrote for them (sounds_like). Use it to read a transcript right.
    """

    static let dictionaryInstructions = """
    Annotate keeps a dictionary of this person's names and technical words. You help it grow. \
    When a screenshot, a window title or a URL shows a word that the transcript spells another way, call \
    correct_transcript for that line: it fixes the line, keeps the original, and teaches the pair. \
    Pass teach false when the wrong words are ordinary speech that is right in other places: Annotate does \
    not learn common words or phrases (slot, any sort, you know) or acronyms (ICPs) as sounds_like forms. \
    Call add_dictionary_term for a name, product or technical word that the meetings will use again, with \
    sounds_like when you see what the recognizer wrote for it. read_dictionary lists what is known. \
    What you write in action items, notes and the summary also teaches the dictionary, so spell names as the \
    screen shows them, and put code in backticks. You cannot change a term that the person pinned or typed, \
    and you cannot bring back a term that the person ignored.
    """

    static func tool(_ name: String, _ title: String, _ description: String, _ properties: [String: JSONValue],
                     required: [String] = [], writes: Bool = false) -> JSONValue {
        [
            "name": .string(name), "title": .string(title), "description": .string(description),
            "inputSchema": ["type": "object", "properties": .object(properties),
                            "required": .array(required.map { .string($0) }), "additionalProperties": false],
            "annotations": ["readOnlyHint": .bool(!writes), "destructiveHint": false, "idempotentHint": .bool(!writes), "openWorldHint": false],
        ]
    }

    static let sessionArg: JSONValue = ["type": "string", "description": "Session folder name, a unique part of it, a word of the title, a path, or \"latest\"."]
    static let timeArg = "UTC (2026-12-17T04:52:13Z), clock time on the session day (04:52), or video offset (+00:03:14)."

    static let readTools: [JSONValue] = [
        tool("list_sessions", "List sessions", "List the recorded sessions, newest first, with counts of moments and recordings.", [:]),
        tool("read_session", "Read a session",
             "Read one session as Markdown: recordings, every moment with its ink and the words around it, and the transcript.",
             ["session": sessionArg,
              "include_transcript": ["type": "boolean", "description": "Include the full transcript. Default true."]],
             required: ["session"]),
        tool("list_moments", "List moments", "List the moments of a session, optionally between two times.",
             ["session": sessionArg,
              "from": ["type": "string", "description": .string("Start. \(timeArg)")],
              "to": ["type": "string", "description": .string("End. \(timeArg)")]],
             required: ["session"]),
        tool("read_moment", "Read a moment",
             "Read one moment: when it was drawn, where the ink is, the words around it, and the screenshot with the ink.",
             ["session": sessionArg,
              "moment": ["type": "string", "description": .string("Moment id, number (1 = first), or a time. A time picks the moment that contains it or the nearest one within 2 minutes. \(timeArg)")],
              "include_image": ["type": "boolean", "description": "Attach the screenshot. Default true."]],
             required: ["session", "moment"]),
        tool("read_transcript", "Read transcript",
             "Read transcript lines in a time window. Use from and to, or around with window_seconds.",
             ["session": sessionArg,
              "from": ["type": "string", "description": .string("Start. \(timeArg)")],
              "to": ["type": "string", "description": .string("End. \(timeArg)")],
              "around": ["type": "string", "description": .string("Center of the window. \(timeArg)")],
              "window_seconds": ["type": "integer", "description": "Seconds on each side of around. Default 30."]],
             required: ["session"]),
        tool("read_timeline", "Read the timeline",
             "Read the session minute by minute: moments with screenshot paths, spoken lines and action items in each minute. Use it to walk the meeting screen by screen.",
             ["session": sessionArg,
              "from": ["type": "string", "description": .string("Start. \(timeArg)")],
              "to": ["type": "string", "description": .string("End. \(timeArg)")],
              "bucket_minutes": ["type": "integer", "description": "Minutes per row. Default 1."],
              "include_empty": ["type": "boolean", "description": "Keep minutes where nothing happened. Default false."]],
             required: ["session"]),
        tool("read_frame", "Read a video frame",
             "Read the recorded screen at any time as an image, also where no moment was drawn. Use it to see the screen of each minute. Video frames need macOS; elsewhere, or when the video cannot be read, it returns the screenshot of a moment within 5 s.",
             ["session": sessionArg, "at": ["type": "string", "description": .string("The time. \(timeArg)")]],
             required: ["session", "at"]),
        tool("read_work", "Read the work",
             "Read what agents recorded for the session: summary, action items by screen with status, themes, and the work log. Then the follow-ups of the summary that Annotate wrote for the person, each with its state.",
             ["session": sessionArg], required: ["session"]),
        tool("list_action_items", "List action items",
             "List action items, filtered and grouped, and the follow-ups of the summary that no item tracks yet (F1, F2, ...). Use it to see what is done and what is left.",
             ["session": sessionArg,
              "status": ["type": "string", "enum": ["open", "in_progress", "done", "wont_do"], "description": "Only items with this status."],
              "theme": ["type": "string", "description": "Only items with this theme."],
              "screen": ["type": "string", "description": "Only items whose screen name, URL, app or window contains this text."],
              "group_by": ["type": "string", "enum": ["screen", "theme", "status", "minute"], "description": "Group the list. Default screen."]],
             required: ["session"]),
    ]

    static let screenProps: [String: JSONValue] = [
        "app": ["type": "string", "description": "The app on screen, for example Google Chrome."],
        "window": ["type": "string", "description": "The window or tab title."],
        "url": ["type": "string", "description": "The URL on screen, when there is one."],
        "screen_name": ["type": "string", "description": "A short name for the screen, for example Billing settings. Items group by it."],
    ]

    static let writeTools: [JSONValue] = [
        tool("add_action_item", "Add an action item",
             "Record one thing to fix or follow up, tied to a time or a moment and a screen. Returns its id (A1, A2, ...). A moment gives the time and the screenshot. Screen fields you leave out come from what Annotate recorded at that time (app, window, URL).",
             screenProps.merging([
                "session": sessionArg,
                "title": ["type": "string", "description": "What to do, as one short imperative sentence."],
                "detail": ["type": "string", "description": "What was seen and said, and why it matters."],
                "at": ["type": "string", "description": .string("When it came up. \(timeArg)")],
                "moment": ["type": "string", "description": "The moment it came from: id, number or time."],
                "themes": ["type": "array", "items": ["type": "string"], "description": "Lowercase tags to group by, for example billing, copy, bug."],
                "status": ["type": "string", "enum": ["open", "in_progress", "done", "wont_do"], "description": "Default open."],
                "priority": ["type": "string", "description": "For example high, medium, low."],
                "owner": ["type": "string", "description": "Who does it."],
             ]) { a, _ in a },
             required: ["session", "title"], writes: true),
        tool("update_action_item", "Update an action item",
             "Change the status or fields of an action item, and add a note. The id is an action item (A3) or a follow-up of the summary (F1): a follow-up becomes an action item at its first change. Give link when a change fixed it: the commit, pull request or ticket goes on the item and in the work log, and the person sees it in Annotate. Status changes are kept in the item history.",
             screenProps.merging([
                "session": sessionArg,
                "id": ["type": "string", "description": "The item id, for example A3, or the id of a follow-up of the summary, for example F1."],
                "status": ["type": "string", "enum": ["open", "in_progress", "done", "wont_do"]],
                "title": ["type": "string"], "detail": ["type": "string"],
                "themes": ["type": "array", "items": ["type": "string"], "description": "Replace the themes."],
                "add_themes": ["type": "array", "items": ["type": "string"], "description": "Add themes."],
                "priority": ["type": "string"], "owner": ["type": "string"],
                "note": ["type": "string", "description": "What changed or why, for example the fix or the reason for wont_do."],
                "link": ["type": "string", "description": "The URL of the change that did it: a commit, a pull request or a ticket. It is logged as a fix for the item."],
             ]) { a, _ in a },
             required: ["session", "id"], writes: true),
        tool("log_work", "Log work",
             "Add an entry to the work log: worked_on (what you looked at or did), fix (a change, with a link), or note.",
             ["session": sessionArg,
              "kind": ["type": "string", "enum": ["worked_on", "fix", "note"]],
              "text": ["type": "string", "description": "One or two sentences."],
              "items": ["type": "array", "items": ["type": "string"], "description": "Action item ids this is about. A follow-up id of the summary (F1) works too."],
              "link": ["type": "string", "description": "A PR, commit or ticket URL."]],
             required: ["session", "kind", "text"], writes: true),
        tool("set_summary", "Set the summary",
             "Write the session summary: what the meeting covered, what was done, and what is left. It replaces the previous summary.",
             ["session": sessionArg, "text": ["type": "string", "description": "Markdown, a few short paragraphs or bullets."]],
             required: ["session", "text"], writes: true),
    ]

    static let kindProp: JSONValue = ["type": "string", "enum": ["person", "product", "acronym", "code", "other"],
                                      "description": "What the word is. Default other."]

    static let dictionaryReadTools: [JSONValue] = [
        tool("read_dictionary", "Read the dictionary",
             "List the names and technical words that Annotate knows for this person: each term, what the recognizer wrote for it (sounds_like), where it came from and how often it was used. Read it before you trust the spelling of a name in a transcript.",
             ["state": ["type": "string", "enum": ["active", "suggested", "ignored"], "description": "Only terms in this state. Default: active and suggested."],
              "kind": ["type": "string", "enum": ["person", "product", "acronym", "code", "other"], "description": "Only terms of this kind."],
              "text": ["type": "string", "description": "Only terms that have this text, in the term or in a sounds_like form."],
              "limit": ["type": "integer", "description": "The most terms to return. Default 200."]]),
    ]

    static let dictionaryWriteTools: [JSONValue] = [
        tool("add_dictionary_term", "Add a dictionary term",
             "Add a name, a product or a technical word to the dictionary, spelled as the screen shows it. It is active at once: the recognizer and search use it. Call it when a screenshot shows a word that the meetings will use again, above all one that the transcript spells differently. For a term that exists, this adds the sounds_like forms and the evidence.",
             ["text": ["type": "string", "description": "The word as it must be written, for example kubectl or Dana Ruiz."],
              "kind": kindProp,
              "sounds_like": ["type": "array", "items": ["type": "string"], "description": "What the recognizer wrote for it, for example cube cuddle. Only forms you saw in a transcript."],
              "session": ["type": "string", "description": "The session where you saw it. The same spellings as the other tools."],
              "moment": ["type": "string", "description": "The moment where you saw it: id, number or time."],
              "note": ["type": "string", "description": "Where you saw it, in a few words, for example: on the terminal screenshot."]],
             required: ["text"], writes: true),
        tool("update_dictionary_term", "Update a dictionary term",
             "Change a term: rename it, set the kind, add or remove sounds_like forms, or set it to ignored when it is wrong. On a term that the person pinned or typed you can only add sounds_like forms. You cannot bring back a term that the person ignored.",
             ["text": ["type": "string", "description": "The term to change."],
              "rename": ["type": "string", "description": "The right spelling."],
              "kind": ["type": "string", "enum": ["person", "product", "acronym", "code", "other"]],
              "add_sounds_like": ["type": "array", "items": ["type": "string"], "description": "More forms that the recognizer wrote for it."],
              "remove_sounds_like": ["type": "array", "items": ["type": "string"], "description": "Forms that are wrong."],
              "state": ["type": "string", "enum": ["active", "suggested", "ignored"]],
              "session": ["type": "string", "description": "The session that shows why."],
              "note": ["type": "string", "description": "Why, in a few words."]],
             required: ["text"], writes: true),
        tool("correct_transcript", "Correct the transcript",
             "Fix one place where the transcript has the wrong words, for example cube cuddle where the screen shows kubectl. The line keeps its original text, so the person can undo the fix. The pair also goes to the dictionary, so the next transcript gets it right. This is the only way to change transcript text. It rewrites transcript.json, transcript.md, SESSION.md and session.json of the session.",
             ["session": sessionArg,
              "from": ["type": "string", "description": "The wrong words, as the transcript has them."],
              "to": ["type": "string", "description": "The right words."],
              "line": ["type": "integer", "description": "The line number in the transcript, from 1. Leave it out when only one line has the words."],
              "at": ["type": "string", "description": .string("A time near the line, in place of line. \(timeArg)")],
              "term": ["type": "string", "description": "The dictionary term behind the fix, when it is not the same as to."],
              "kind": kindProp,
              "teach": ["type": "boolean", "description": "Teach the dictionary the pair. Default true. Pass false when the wrong words are ordinary speech that is right elsewhere, for example slot for slop, or ICPs for a name."]],
             required: ["session", "from", "to"], writes: true),
    ]

    func call(_ name: String, _ args: JSONValue) -> JSONValue {
        do {
            switch name {
            case "list_sessions": return try listSessions()
            case "read_session": return try readSession(args)
            case "list_moments": return try listMoments(args)
            case "read_moment": return try readMoment(args)
            case "read_transcript": return try readTranscript(args)
            case "read_timeline": return try readTimeline(args)
            case "read_frame": return try readFrame(args)
            case "read_work": return try readWork(args)
            case "list_action_items": return try listItems(args)
            case "add_action_item": return try addItem(args)
            case "update_action_item": return try updateItem(args)
            case "log_work": return try logWork(args)
            case "set_summary": return try setSummary(args)
            case "read_dictionary": return try readDictionary(args)
            case "add_dictionary_term": return try addTerm(args)
            case "update_dictionary_term": return try updateTerm(args)
            case "correct_transcript": return try correctTranscript(args)
            default: return toolError("Unknown tool: \(name)")
            }
        } catch {
            return toolError(String(describing: error))
        }
    }

    private func toolError(_ text: String) -> JSONValue {
        ["content": [["type": "text", "text": .string(text)]], "isError": true]
    }

    private func ok(_ text: String, structured: JSONValue? = nil, extra: [JSONValue] = []) -> JSONValue {
        var r: [String: JSONValue] = ["content": .array([["type": "text", "text": .string(text)]] + extra), "isError": false]
        if let structured { r["structuredContent"] = structured }
        return .object(r)
    }

    private struct MissingArgument: Error, CustomStringConvertible {
        let name: String
        var description: String { "Missing argument: \(name)" }
    }

    private struct BadArgument: Error, CustomStringConvertible {
        let text: String
        var description: String { text }
    }

    private func session(_ args: JSONValue) throws -> AgentSession {
        guard let ref = args["session"]?.stringValue, !ref.isEmpty else { throw MissingArgument(name: "session") }
        return try open(ref)
    }

    /// The person marked the session: no AI service gets its text. An agent is one.
    private struct KeptFromAI: Error, CustomStringConvertible {
        var description: String {
            "The person keeps this session away from AI services, so Annotate does not give it to an agent. "
                + "Only the person can change that: the menu of the session in Annotate, Keep Away from AI Services."
        }
    }

    /// This server serves one session, and the client asked for another.
    private struct NotServed: Error, CustomStringConvertible {
        let only: String
        var description: String { "This server serves one session only: \(only). Use it as the session." }
    }

    /// Opens a session for a tool. A session with the mark of `SessionPrivacy` does not open.
    /// A server for one session opens that session and no other, also not by a path.
    private func open(_ ref: String) throws -> AgentSession {
        var s: AgentSession
        if let only {
            let folder = root.appendingPathComponent(only, isDirectory: true)
            if ref.trimmingCharacters(in: .whitespaces) == "latest" {
                s = try AgentSession(folder: folder)
            } else {
                s = try AgentSession.open(ref, root: root)
                guard s.folder.standardizedFileURL.path == folder.standardizedFileURL.path else { throw NotServed(only: only) }
            }
        } else {
            s = try AgentSession.open(ref, root: root)
        }
        guard !SessionPrivacy.isMarked(folder: s.folder) else { throw KeptFromAI() }
        return s
    }

    /// Notes that the client read or wrote the session, for the app ("Claude Code is reading…").
    private func note(_ s: AgentSession, _ tool: String, wrote: Bool = false, image: String? = nil, hint: String? = nil) {
        activity?.note(session: s.manifest.id, tool: tool, client: client.get(), wrote: wrote, image: image, hint: hint)
    }

    /// The dictionary terms of some lines, as one line of text and as JSON. Nil when there are none.
    private func terms(in texts: [String]) -> (text: String, json: JSONValue)? {
        guard let dictionary, !texts.isEmpty else { return nil }
        let found = dictionary.load().terms(in: texts.joined(separator: "\n"))
        guard !found.isEmpty else { return nil }
        let text = "Dictionary terms in these lines: " + found.map { t in
            t.soundsLike.isEmpty ? t.text : "\(t.text) (heard as: \(t.soundsLike.joined(separator: ", ")))"
        }.joined(separator: "; ")
        return (text, .array(found.map { ["text": .string($0.text), "kind": .string($0.kind.rawValue),
                                          "sounds_like": .array($0.soundsLike.map { .string($0) })] }))
    }

    /// Teaches the dictionary what the agent wrote. Returns a line for the reply, or nothing.
    private func learn(_ s: AgentSession) -> String {
        guard let dictionary, let learned = try? DictionaryLearner.learnFromWork(s, in: dictionary, isKnownWord: isKnownWord),
              !learned.isEmpty else { return "" }
        return " Dictionary: " + learned.map { t in
            t.soundsLike.isEmpty ? t.text : "\(t.text) (heard as \(t.soundsLike.joined(separator: ", ")))"
        }.joined(separator: ", ") + "."
    }

    private func time(_ args: JSONValue, _ key: String, _ s: AgentSession) throws -> UTCStamp? {
        guard let raw = args[key]?.stringValue, !raw.isEmpty else { return nil }
        return try s.resolve(raw)
    }

    private func listSessions() throws -> JSONValue {
        // A session that the person keeps away from AI services is not listed, not even by name.
        let all = AgentSession.list(root: root).filter { only == nil || $0.id == only }
        let rows = all.filter { !SessionPrivacy.isMarked(folder: URL(fileURLWithPath: $0.path, isDirectory: true)) }
        var text = rows.isEmpty ? "No sessions in \(root.path)." : rows.map {
            "\($0.id) · \($0.moments) moments · \($0.recordings) recordings · transcript \($0.transcript ? "yes" : "no")"
        }.joined(separator: "\n")
        let kept = all.count - rows.count
        if kept > 0 {
            text += "\n\(kept) \(kept == 1 ? "session is" : "sessions are") kept away from AI services by the person and not listed."
        }
        return ok(text, structured: ["sessions": try JSONValue.encode(rows), "kept_from_ai": .number(Double(kept))])
    }

    private func readSession(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        var o = AgentExport.Options()
        o.includeTranscript = args["include_transcript"]?.boolValue ?? true
        let b = try AgentExport.bundle(s, options: o)
        note(s, "read_session")
        var text = AgentExport.markdown(b)
        var structured = try JSONValue.encode(b)
        let insights = SessionInsights.load(folder: s.folder)
        let ups = WorkStore.load(s).followUps(of: insights)
        if let summary = insights?.summary, !summary.isEmpty {
            text += "\n## Summary in Annotate\n\nThe summary that the person sees. A model wrote it from the transcript.\n\n\(summary)\n"
            structured = with(structured, "annotate_summary", .string(summary))
        }
        if let section = followUpSection(ups, heading: "## Follow-ups of the summary") {
            text += "\n" + section + "\n"
            structured = with(structured, "follow_ups", try JSONValue.encode(ups))
        }
        return ok(text, structured: structured)
    }

    /// An object with one more key. Another value comes back as it is.
    private func with(_ value: JSONValue, _ key: String, _ member: JSONValue) -> JSONValue {
        guard case .object(var o) = value else { return value }
        o[key] = member
        return .object(o)
    }

    /// The follow-ups of the summary as lines, with how to settle one. Nil when there are none.
    private func followUpSection(_ ups: [FollowUp], heading: String) -> String? {
        guard !ups.isEmpty else { return nil }
        var lines = [heading, ""] + ups.map { "- " + $0.line }
        if !readOnly, ups.contains(where: { !$0.isSettled }) {
            lines += ["", Self.followUpHint]
        }
        return lines.joined(separator: "\n")
    }

    static let followUpHint = "To settle a follow-up, call update_action_item with its id, status done, a note on what you did, "
        + "and link with the commit or pull request. The person sees it as done in Annotate, with the link."

    private func listMoments(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        var o = AgentExport.Options()
        o.includeTranscript = false
        o.from = try time(args, "from", s)
        o.to = try time(args, "to", s)
        let b = try AgentExport.bundle(s, options: o)
        let text = b.moments.isEmpty ? "No moments in that range." : b.moments.map {
            "\($0.number). \($0.clock)\($0.videoClock.map { " · video \($0)" } ?? "") · \($0.shapes) · \($0.ink) · id \($0.id)"
        }.joined(separator: "\n")
        return ok(text, structured: ["moments": try JSONValue.encode(b.moments)])
    }

    private func readMoment(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        guard let ref = args["moment"]?.stringValue, !ref.isEmpty else { throw MissingArgument(name: "moment") }
        let m = try s.moment(ref)
        var o = AgentExport.Options()
        o.includeTranscript = false
        o.maxImageEdge = maxImageEdge
        o.from = m.startedAt
        o.to = m.endedAt
        let entry = try AgentExport.bundle(s, options: o).moments.first { $0.id == m.id }!
        note(s, "read_moment", hint: "\(entry.number)")
        var lines = ["Moment \(entry.number) of \(s.manifest.moments.count) in \(s.manifest.id)",
                     "Drawn \(entry.startedAt.rfc3339) to \(entry.endedAt.rfc3339) (\(entry.mode.rawValue) mode)"]
        if let v = entry.videoClock, let r = entry.recording { lines.append("Video: \(v) into \(r)") }
        if let sc = entry.screen { lines.append("On screen: \(sc.summary)") }
        lines.append("Ink: \(entry.ink)")
        if !entry.shapes.isEmpty { lines.append("Shapes: \(entry.shapes)") }
        if let img = entry.image { lines.append("Screenshot: \(img.file)") }
        if entry.saidAround.isEmpty {
            lines.append(s.transcript.isEmpty ? "No transcript yet." : "Nothing was said around this moment.")
        } else {
            lines.append("Said around it (\(TranscriptFixer.caution)):")
            lines += entry.saidAround.map { "[\($0.clock)] \($0.speaker.rawValue): \($0.text)\($0.mark)" }
            if let known = terms(in: entry.saidAround.map(\.text)) { lines.append(known.text) }
        }
        var extra: [JSONValue] = []
        if args["include_image"]?.boolValue ?? true, let url = s.screenshotURL(m), let data = try? Data(contentsOf: url) {
            let png = scaler.scale(png: data, maxLongEdge: maxImageEdge) ?? data
            extra.append(["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"])
            note(s, "read_moment", image: m.id, hint: "\(entry.number)")
        }
        return ok(lines.joined(separator: "\n"), structured: try JSONValue.encode(entry), extra: extra)
    }

    private func readTranscript(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        var from = try time(args, "from", s)
        var to = try time(args, "to", s)
        if let center = try time(args, "around", s) {
            let w = Int64(args["window_seconds"]?.intValue ?? 30) * 1000
            from = center.advanced(byMilliseconds: -w)
            to = center.advanced(byMilliseconds: w)
        }
        let window = s.transcript(from: from, to: to)
        let lines = window.map(AgentExport.line)
        note(s, "read_transcript")
        var structured: [String: JSONValue] = ["lines": try JSONValue.encode(lines)]
        let text: String
        if s.transcript.isEmpty { text = "This session has no transcript yet." }
        else if lines.isEmpty { text = "No transcript lines in that window." }
        else {
            // The line number is the place in the whole transcript, for correct_transcript.
            let numbers = window.map { seg in (s.transcript.firstIndex(of: seg) ?? 0) + 1 }
            var out = [TranscriptFixer.caution]
            out += zip(numbers, lines).map { n, l in
                "\(n). [\(l.clock) +\(SessionMarkdown.clock(l.offsetMs))] \(l.speaker.rawValue): \(l.text)\(l.mark)"
            }
            structured["line_numbers"] = .array(numbers.map { .number(Double($0)) })
            structured["caution"] = .string(TranscriptFixer.caution)
            if let known = terms(in: lines.map(\.text)) {
                out.append(known.text)
                structured["dictionary_terms"] = known.json
            }
            text = out.joined(separator: "\n")
        }
        return ok(text, structured: .object(structured))
    }

    // MARK: Timeline and work

    private func strings(_ v: JSONValue?) -> [String]? {
        switch v {
        case .array(let a)?: return a.compactMap(\.stringValue)
        case .string(let s)?: return s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        default: return nil
        }
    }

    private func status(_ v: JSONValue?) throws -> SessionWork.Status? {
        guard let raw = v?.stringValue, !raw.isEmpty else { return nil }
        guard let st = SessionWork.Status(rawValue: raw) else {
            throw BadArgument(text: "status must be one of open, in_progress, done, wont_do.")
        }
        return st
    }

    private func screen(_ args: JSONValue) -> SessionWork.Screen? {
        let sc = SessionWork.Screen(app: args["app"]?.stringValue, window: args["window"]?.stringValue,
                                    url: args["url"]?.stringValue, name: args["screen_name"]?.stringValue)
        return sc.isEmpty ? nil : sc
    }

    private func readTimeline(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        let buckets = AgentTimeline.build(s, work: WorkStore.load(s),
                                          bucketMs: Int64(max(1, args["bucket_minutes"]?.intValue ?? 1)) * 60_000,
                                          from: try time(args, "from", s), to: try time(args, "to", s),
                                          includeEmpty: args["include_empty"]?.boolValue ?? false)
        note(s, "read_timeline")
        var text = AgentTimeline.markdown(buckets)
        let said = buckets.flatMap { $0.said.map(\.text) }
        if !said.isEmpty {
            text = TranscriptFixer.caution + "\n\n" + text
            if let known = terms(in: said) { text += "\n" + known.text + "\n" }
        }
        return ok(text, structured: ["minutes": try JSONValue.encode(buckets)])
    }

    private func readFrame(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        guard let at = try time(args, "at", s) else { throw MissingArgument(name: "at") }
        note(s, "read_frame")
        let problem: String
        if let pos = s.videoPosition(of: at) {
            let file = s.folder.appendingPathComponent(pos.file)
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int
            if size == nil {
                problem = "The recording file \(pos.file) is missing."
            } else if size == 0 {
                problem = "The recording file \(pos.file) is empty."
            } else if let frames {
                do {
                    let png = try frames.frame(video: file, offsetMs: pos.offsetMs, maxLongEdge: maxImageEdge)
                    if let m = s.nearestMoment(to: at, toleranceMs: 5_000) { note(s, "read_frame", image: m.id) }
                    return ok("Frame at \(at.rfc3339), video \(SessionMarkdown.clock(pos.offsetMs, milliseconds: true)) in \(pos.file)",
                              structured: ["at": .string(at.rfc3339), "recording": .string(pos.file),
                                           "video_offset_ms": .number(Double(pos.offsetMs)), "source": "video"],
                              extra: [image(png)])
                } catch {
                    problem = "Annotate cannot read a frame from \(pos.file). The file may be damaged."
                }
            } else {
                problem = "Video frames need the macOS build of annotate."
            }
        } else {
            problem = "No recording covers \(at.rfc3339)."
        }
        // Fall back to the screenshot of a moment at that time (within 5 s).
        if let m = s.nearestMoment(to: at, toleranceMs: 5_000), let url = s.screenshotURL(m), let data = try? Data(contentsOf: url) {
            let png = scaler.scale(png: data, maxLongEdge: maxImageEdge) ?? data
            note(s, "read_frame", image: m.id)
            return ok("\(problem) Showing the screenshot of moment \(s.number(of: m)) at \(m.endedAt.rfc3339) instead.",
                      structured: ["at": .string(m.endedAt.rfc3339), "moment": .string(m.id), "source": "moment"],
                      extra: [image(png)])
        }
        return toolError(problem + " No moment is within 5 s of that time.")
    }

    private func image(_ png: Data) -> JSONValue {
        ["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"]
    }

    private func readWork(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        let w = WorkStore.load(s)
        note(s, "read_work")
        var text = WorkMarkdown.render(w, session: s)
        var structured = try JSONValue.encode(w)
        let ups = w.followUps(of: SessionInsights.load(folder: s.folder))
        if let section = followUpSection(ups, heading: "## Follow-ups of the summary") {
            text += (text.hasSuffix("\n\n") ? "" : "\n") + section + "\n"
            structured = with(structured, "follow_ups", try JSONValue.encode(ups))
        }
        return ok(text, structured: structured)
    }

    private func listItems(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        let w = WorkStore.load(s)
        let st = try status(args["status"])
        let theme = args["theme"]?.stringValue?.lowercased()
        let screenText = args["screen"]?.stringValue?.lowercased()
        let items = w.items.filter { i in
            (st.map { i.status == $0 } ?? true)
                && (theme.map { i.themes.contains($0) } ?? true)
                && (screenText.map { t in
                    [i.screen?.name, i.screen?.url, i.screen?.app, i.screen?.window].compactMap { $0?.lowercased() }.contains { $0.contains(t) }
                } ?? true)
        }
        let grouping = SessionWork.Grouping(rawValue: args["group_by"]?.stringValue ?? "screen") ?? .screen
        let groups = w.grouped(by: grouping, items: items)
        let c = w.counts
        var lines = ["\(items.count) of \(c.total) items · open \(c.open) · in progress \(c.inProgress) · done \(c.done) · won't do \(c.wontDo)"]
        for g in groups {
            lines.append("")
            lines.append("\(g.key):")
            lines += g.items.map { item in
                "- " + WorkMarkdown.itemLine(item) + (item.screenshot.map { " · \($0)" } ?? "")
                    + (w.fix(for: item.id)?.link.map { " · fix <\($0)>" } ?? "")
            }
        }
        let structuredGroups: [JSONValue] = try groups.map {
            ["key": .string($0.key), "items": .array(try $0.items.map(JSONValue.encode))]
        }
        // The follow-ups of the summary. One that an item tracks is in the groups above. A line of the
        // summary alone is open and has no theme and no screen, so only those filters let it pass.
        let ups = theme == nil && screenText == nil
            ? w.followUps(of: SessionInsights.load(folder: s.folder)).filter { up in st.map { up.status == $0 } ?? true }
            : []
        if let section = followUpSection(ups.filter { $0.item == nil }, heading: "Follow-ups of the summary, with no action item yet:") {
            lines += ["", section]
        }
        return ok(lines.joined(separator: "\n"),
                  structured: ["counts": try JSONValue.encode(c), "group_by": .string(grouping.rawValue), "groups": .array(structuredGroups),
                               "follow_ups": try JSONValue.encode(ups)])
    }

    /// The id of an action item for the id that an agent gave. `F1` names a follow-up of the summary:
    /// it gets its action item at the first use, and the same one after that.
    private func itemID(_ given: String, in s: AgentSession) throws -> String {
        try WorkStore.itemID(given, by: client.get(), in: s)
    }

    private func addItem(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        guard let title = args["title"]?.stringValue else { throw MissingArgument(name: "title") }
        var n = WorkStore.NewItem(title: title)
        n.detail = args["detail"]?.stringValue
        n.at = try time(args, "at", s)
        n.moment = args["moment"]?.stringValue
        n.screen = screen(args)
        n.themes = strings(args["themes"]) ?? []
        n.status = try status(args["status"]) ?? .open
        n.priority = args["priority"]?.stringValue
        n.owner = args["owner"]?.stringValue
        n.by = client.get()
        let item = try WorkStore.add(n, to: s)
        note(s, "add_action_item", wrote: true)
        return ok("Added \(item.id): " + WorkMarkdown.itemLine(item) + learn(s), structured: try JSONValue.encode(item))
    }

    private func updateItem(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        guard let given = args["id"]?.stringValue else { throw MissingArgument(name: "id") }
        var c = WorkStore.ItemChange()
        c.status = try status(args["status"])
        c.title = args["title"]?.stringValue
        c.detail = args["detail"]?.stringValue
        c.screen = screen(args)
        c.themes = strings(args["themes"])
        c.addThemes = strings(args["add_themes"]) ?? []
        c.priority = args["priority"]?.stringValue
        c.owner = args["owner"]?.stringValue
        c.note = args["note"]?.stringValue
        c.by = client.get()
        // A follow-up of the summary gets its action item here, after the arguments passed their checks.
        let id = try itemID(given, in: s)
        let (item, fix) = try WorkStore.change(id, c, fix: args["link"]?.stringValue, in: s)
        note(s, "update_action_item", wrote: true)
        var text = "Updated \(item.id): " + WorkMarkdown.itemLine(item)
        var structured = try JSONValue.encode(item)
        if item.followUp != nil, item.id.lowercased() != given.trimmingCharacters(in: .whitespaces).lowercased() {
            text += "\nIt is the follow-up of the summary. Its id is \(item.id) from now on."
        }
        if let link = fix?.link {
            text += "\nFix logged for \(item.id): <\(link)>"
            structured = with(structured, "link", .string(link))
        }
        return ok(text + learn(s), structured: structured)
    }

    private func logWork(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        guard let raw = args["kind"]?.stringValue, let kind = SessionWork.LogEntry.Kind(rawValue: raw) else {
            throw BadArgument(text: "kind must be one of worked_on, fix, note.")
        }
        let text = args["text"]?.stringValue ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WorkStore.Failure.empty("text") }
        let ids = try (strings(args["items"]) ?? []).map { try itemID($0, in: s) }
        let e = try WorkStore.log(kind, text, items: ids, link: args["link"]?.stringValue, by: client.get(), in: s)
        note(s, "log_work", wrote: true)
        return ok("Logged \(e.kind.rawValue) at \(e.at.rfc3339)." + learn(s), structured: try JSONValue.encode(e))
    }

    private func setSummary(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        let sum = try WorkStore.setSummary(args["text"]?.stringValue ?? "", by: client.get(), in: s)
        note(s, "set_summary", wrote: true)
        return ok("Summary saved at \(sum.updatedAt.rfc3339)." + learn(s), structured: try JSONValue.encode(sum))
    }

    // MARK: Dictionary

    private func store() throws -> DictionaryStore {
        guard let dictionary else { throw BadArgument(text: "This server has no dictionary.") }
        return dictionary
    }

    private func kind(_ v: JSONValue?) throws -> DictionaryTerm.Kind? {
        guard let raw = v?.stringValue, !raw.isEmpty else { return nil }
        guard let k = DictionaryTerm.Kind(rawValue: raw) else {
            throw BadArgument(text: "kind must be one of person, product, acronym, code, other.")
        }
        return k
    }

    private func termState(_ v: JSONValue?) throws -> DictionaryTerm.State? {
        guard let raw = v?.stringValue, !raw.isEmpty else { return nil }
        guard let st = DictionaryTerm.State(rawValue: raw) else {
            throw BadArgument(text: "state must be one of active, suggested, ignored.")
        }
        return st
    }

    static func termLine(_ t: DictionaryTerm) -> String { t.line }

    private func readDictionary(_ args: JSONValue) throws -> JSONValue {
        let d = try store().load()
        let state = try termState(args["state"])
        var list = d.filter(state: state, kind: try kind(args["kind"]), text: args["text"]?.stringValue)
        if state == nil { list.removeAll { $0.state == .ignored } }
        let limit = max(1, args["limit"]?.intValue ?? 200)
        let shown = Array(list.prefix(limit))
        var lines = ["\(list.count) terms" + (list.count > shown.count ? ", the first \(shown.count) shown" : "") + "."]
        lines += shown.map(Self.termLine)
        return ok(lines.joined(separator: "\n"), structured: ["count": .number(Double(list.count)), "terms": try JSONValue.encode(shown)])
    }

    /// The place a term was seen, from the session and moment arguments.
    private func evidence(_ args: JSONValue) throws -> (DictionaryTerm.Evidence?, AgentSession?) {
        guard let ref = args["session"]?.stringValue, !ref.isEmpty else {
            let note = args["note"]?.stringValue
            return (note.map { .init(note: $0) }, nil)
        }
        let s = try open(ref)
        let moment = try args["moment"]?.stringValue.flatMap { $0.isEmpty ? nil : try s.moment($0) }
        return (.init(session: s.manifest.id, moment: moment?.id, at: moment?.endedAt, note: args["note"]?.stringValue), s)
    }

    private func addTerm(_ args: JSONValue) throws -> JSONValue {
        guard let text = args["text"]?.stringValue else { throw MissingArgument(name: "text") }
        let (proof, s) = try evidence(args)
        let k = try kind(args["kind"])
        let actor = DictionaryActor.agent(client.get())
        let term = try store().update {
            try $0.add(text, kind: k, soundsLike: strings(args["sounds_like"]) ?? [], evidence: proof, by: actor,
                       demo: s?.manifest.demo == true, isKnownWord: isKnownWord, now: .now())
        }
        if let s { note(s, "add_dictionary_term", wrote: true) }
        return ok("In the dictionary: " + Self.termLine(term), structured: try JSONValue.encode(term))
    }

    private func updateTerm(_ args: JSONValue) throws -> JSONValue {
        guard let text = args["text"]?.stringValue else { throw MissingArgument(name: "text") }
        let (proof, s) = try evidence(args)
        var u = SmartDictionary.TermUpdate()
        u.rename = args["rename"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        u.kind = try kind(args["kind"])
        u.addSoundsLike = strings(args["add_sounds_like"]) ?? []
        u.removeSoundsLike = strings(args["remove_sounds_like"]) ?? []
        u.state = try termState(args["state"])
        u.evidence = proof
        let actor = DictionaryActor.agent(client.get())
        let term = try store().update { try $0.update(text, u, by: actor, isKnownWord: isKnownWord, now: .now()) }
        if let s { note(s, "update_dictionary_term", wrote: true) }
        return ok("Updated: " + Self.termLine(term), structured: try JSONValue.encode(term))
    }

    private func correctTranscript(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        guard let from = args["from"]?.stringValue, !from.isEmpty else { throw MissingArgument(name: "from") }
        guard let to = args["to"]?.stringValue, !to.isEmpty else { throw MissingArgument(name: "to") }
        guard !s.transcript.isEmpty else { throw BadArgument(text: "This session has no transcript yet.") }
        let done = try TranscriptCorrection.apply(
            s, from: from, to: to, line: args["line"]?.intValue, at: try time(args, "at", s),
            term: args["term"]?.stringValue, kind: try kind(args["kind"]), by: .agent(client.get()), store: try store(),
            isKnownWord: isKnownWord, teach: args["teach"]?.boolValue ?? true)
        note(s, "correct_transcript", wrote: true)

        var text = "Fixed line \(done.line): \(done.fix.from) → \(done.fix.to). It now reads: \(done.text)"
        var structured: [String: JSONValue] = ["line": .number(Double(done.line)), "fix": try JSONValue.encode(done.fix),
                                               "text": .string(done.text)]
        if args["teach"]?.boolValue == false {
            text += "\nThe dictionary is unchanged."
        } else if let term = done.term {
            text += "\nDictionary: " + Self.termLine(term)
            structured["term"] = try JSONValue.encode(term)
        } else if let refusal = done.refusal {
            text += "\nThe line is fixed. The dictionary did not take the word: \(refusal)"
        }
        return ok(text, structured: .object(structured))
    }
}
