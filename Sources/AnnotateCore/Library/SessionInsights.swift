import Foundation

/// Light metadata of one session for search and discovery: a title, a
/// one-line summary, topics, tags, keywords, action items and chapters.
///
/// Claude Code makes it on this Mac (`claude -p`), from the transcript and the
/// ink of the session. It is saved as `insights.json` in the session folder,
/// so a teammate with the synced folder gets it too. Nothing is posted.
public struct SessionInsights: Codable, Sendable, Equatable {
    public struct Chapter: Codable, Sendable, Equatable {
        /// Milliseconds from the start of the recording.
        public var offsetMs: Int64
        public var title: String

        public init(offsetMs: Int64, title: String) {
            self.offsetMs = offsetMs
            self.title = title
        }
    }

    public var schemaVersion: Int = 1
    /// The model alias that made it, for example `haiku`.
    public var model: String
    public var generatedAt: UTCStamp
    /// A fingerprint of the inputs. A new transcript makes it stale.
    public var source: String
    public var title: String?
    public var summary: String?
    public var topics: [String]
    public var tags: [String]
    public var keywords: [String]
    public var actionItems: [String]
    public var chapters: [Chapter]

    public init(model: String, generatedAt: UTCStamp, source: String, title: String? = nil, summary: String? = nil,
                topics: [String] = [], tags: [String] = [], keywords: [String] = [], actionItems: [String] = [],
                chapters: [Chapter] = []) {
        self.model = model
        self.generatedAt = generatedAt
        self.source = source
        self.title = title
        self.summary = summary
        self.topics = topics
        self.tags = tags
        self.keywords = keywords
        self.actionItems = actionItems
        self.chapters = chapters
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? "unknown"
        generatedAt = try c.decode(UTCStamp.self, forKey: .generatedAt)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        topics = try c.decodeIfPresent([String].self, forKey: .topics) ?? []
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        actionItems = try c.decodeIfPresent([String].self, forKey: .actionItems) ?? []
        chapters = try c.decodeIfPresent([Chapter].self, forKey: .chapters) ?? []
    }

    public static let fileName = "insights.json"

    public static func load(folder: URL) -> SessionInsights? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)) else { return nil }
        return try? AnnotateJSON.decoder().decode(SessionInsights.self, from: data)
    }

    public func save(folder: URL) throws {
        try AnnotateJSON.encoder().encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
    }

    /// Words for search, lowercased.
    public var searchText: String {
        ([title, summary].compactMap { $0 } + topics + tags + keywords + actionItems + chapters.map(\.title))
            .joined(separator: " ").lowercased()
    }

    /// The fingerprint of the inputs of a session. It changes when the title,
    /// the transcript or the moments change.
    public static func fingerprint(manifest: SessionManifest, transcript: [TranscriptSegment]) -> String {
        var h: UInt64 = 1469598103934665603
        func mix(_ s: String) { for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 } }
        mix(manifest.title ?? "")
        for s in transcript { mix("\(s.offsetMs)\(s.speaker.rawValue)\(s.text)") }
        for m in manifest.moments { mix(m.id) }
        return "v1-\(transcript.count)-\(manifest.moments.count)-" + String(h, radix: 16)
    }
}

/// Which model makes the insights. `off` sends nothing.
public enum InsightsModel: String, Codable, Sendable, CaseIterable {
    case off
    /// Fast and cheap.
    case haiku
    /// Better titles and topics, slower.
    case sonnet

    public var label: String {
        switch self {
        case .off: return "Off"
        case .haiku: return "Haiku (fast)"
        case .sonnet: return "Sonnet (better)"
        }
    }
}

/// The prompt and the output schema for `claude -p`.
public enum InsightsPrompt {
    /// The JSON Schema of the answer, for `--json-schema`.
    public static let schema = """
    {"type":"object","additionalProperties":false,\
    "required":["title","summary","topics","tags","keywords","action_items","chapters"],\
    "properties":{\
    "title":{"type":"string"},\
    "summary":{"type":"string"},\
    "topics":{"type":"array","items":{"type":"string"}},\
    "tags":{"type":"array","items":{"type":"string"}},\
    "keywords":{"type":"array","items":{"type":"string"}},\
    "action_items":{"type":"array","items":{"type":"string"}},\
    "chapters":{"type":"array","items":{"type":"object","additionalProperties":false,\
    "required":["offset_ms","title"],"properties":{"offset_ms":{"type":"integer"},"title":{"type":"string"}}}}}}
    """

    /// The transcript and ink as plain text, cut to `maxCharacters` from the middle
    /// so that the start and the end of a long meeting both stay.
    public static func make(manifest: SessionManifest, transcript: [TranscriptSegment], meetingTitle: String?,
                            people: [String], maxCharacters: Int = 60_000) -> String {
        let base = manifest.recordings.first?.startedAt ?? manifest.startedAt
        var lines: [String] = transcript.map {
            "[\($0.offsetMs)] \($0.speaker == .me ? "Me" : "Others"): \($0.text)"
        }
        for m in manifest.moments {
            let at = m.videoOffsetMs ?? m.endedAt.milliseconds(since: base)
            lines.append("[\(at)] (ink) \(SessionMarkdown.describeInk(m.strokes))")
        }
        lines.sort { Self.offset($0) < Self.offset($1) }
        var body = lines.joined(separator: "\n")
        if body.count > maxCharacters {
            let half = maxCharacters / 2
            body = String(body.prefix(half)) + "\n[… middle of the meeting left out …]\n" + String(body.suffix(half))
        }
        let header = [
            "You index a recorded meeting for search. Answer only with the JSON object of the schema.",
            "Rules:",
            "- title: at most 8 words, specific, no date. Keep the meeting title if it is already specific.",
            "- summary: one sentence, at most 30 words.",
            "- topics: 2 to 6 short noun phrases. tags: 2 to 8 lowercase single words or kebab-case.",
            "- keywords: up to 15 distinct names, products, numbers and terms that someone may search for.",
            "- action_items: concrete follow-ups that were said, at most 8. Empty when none.",
            "- chapters: 1 to 8 sections in time order. offset_ms is the [number] of the first line of the section.",
            "- Use only what the text says. Do not invent names or facts.",
            "",
            "Meeting title: \(meetingTitle ?? manifest.title ?? "none")",
            "People invited: \(people.isEmpty ? "unknown" : people.joined(separator: ", "))",
            "Started: \(manifest.startedAt.rfc3339)",
            "Lines are [milliseconds from the start] speaker: words. \"Me\" is the person who recorded.",
            "",
            "Transcript and ink:",
        ]
        return header.joined(separator: "\n") + "\n" + (body.isEmpty ? "(no transcript)" : body) + "\n"
    }

    private static func offset(_ line: String) -> Int64 {
        guard line.hasPrefix("["), let end = line.firstIndex(of: "]") else { return 0 }
        return Int64(line[line.index(after: line.startIndex)..<end]) ?? 0
    }
}

/// Reads the answer of `claude -p --output-format json`.
public enum InsightsParser {
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public var message: String
        public var description: String { message }
    }

    struct Answer: Decodable {
        var title: String?
        var summary: String?
        var topics: [String]?
        var tags: [String]?
        var keywords: [String]?
        var actionItems: [String]?
        var chapters: [SessionInsights.Chapter]?
    }

    /// Accepts the JSON envelope with `structured_output`, an envelope whose
    /// `result` text holds the JSON (with or without a code fence), or the
    /// bare answer object.
    public static func parse(_ data: Data, model: String, source: String, now: UTCStamp) throws -> SessionInsights {
        let object = try? JSONSerialization.jsonObject(with: data)
        var answer: Any?
        if let env = object as? [String: Any] {
            if env["is_error"] as? Bool == true {
                throw Failure(message: "Claude Code: \((env["result"] as? String) ?? "the run failed")")
            }
            if let structured = env["structured_output"] {
                answer = structured
            } else if let text = env["result"] as? String {
                answer = try jsonInText(text)
            } else if env["title"] != nil || env["summary"] != nil {
                answer = env
            }
        } else if let text = String(data: data, encoding: .utf8) {
            answer = try jsonInText(text)
        }
        guard let answer, JSONSerialization.isValidJSONObject(answer) else {
            throw Failure(message: "Claude Code gave no insights.")
        }
        let a = try AnnotateJSON.decoder().decode(Answer.self, from: JSONSerialization.data(withJSONObject: answer))
        func clean(_ list: [String]?, _ limit: Int) -> [String] {
            var seen = Set<String>()
            return (list ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
                .prefix(limit).map { String($0.prefix(120)) }
        }
        let title = a.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = a.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        return SessionInsights(
            model: model, generatedAt: now, source: source,
            title: title?.isEmpty == false ? String(title!.prefix(120)) : nil,
            summary: summary?.isEmpty == false ? String(summary!.prefix(400)) : nil,
            topics: clean(a.topics, 8), tags: clean(a.tags?.map { $0.lowercased() }, 10),
            keywords: clean(a.keywords, 20), actionItems: clean(a.actionItems, 10),
            chapters: (a.chapters ?? []).filter { $0.offsetMs >= 0 && !$0.title.isEmpty }
                .sorted { $0.offsetMs < $1.offsetMs }.prefix(12).map { $0 })
    }

    static func jsonInText(_ text: String) throws -> Any? {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8))
    }
}

/// Runs Claude Code in print mode, with no tools, from an empty folder.
public struct ClaudeCodeRunner: Sendable {
    public var executable: URL
    public var model: InsightsModel
    /// Seconds before the run is stopped.
    public var timeout: TimeInterval = 180

    public init(executable: URL, model: InsightsModel) {
        self.executable = executable
        self.model = model
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case off
        case exit(Int32, String)
        case timeout

        public var description: String {
            switch self {
            case .off: return "Insights are off. Set session_insights_model to haiku or sonnet."
            case .exit(let code, let err): return "Claude Code stopped with code \(code). \(err)"
            case .timeout: return "Claude Code did not answer in time."
            }
        }
    }

    /// The arguments. The prompt goes in on standard input.
    public var arguments: [String] {
        ["-p", "--model", model.rawValue, "--output-format", "json", "--json-schema", InsightsPrompt.schema,
         "--permission-mode", "dontAsk", "--disallowedTools", "Bash,Edit,Write,WebFetch,WebSearch,Read,Glob,Grep,Task"]
    }

    /// Sends the prompt and returns standard output.
    public func run(prompt: String) async throws -> Data {
        guard model != .off else { throw Failure.off }
        let exe = executable, args = arguments, limit = timeout
        return try await Task.detached(priority: .utility) {
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-insights-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work) }
            let input = work.appendingPathComponent("prompt.txt")
            try Data(prompt.utf8).write(to: input)
            let outURL = work.appendingPathComponent("out.json"), errURL = work.appendingPathComponent("err.txt")
            _ = FileManager.default.createFile(atPath: outURL.path, contents: nil)
            _ = FileManager.default.createFile(atPath: errURL.path, contents: nil)
            let p = Process()
            p.executableURL = exe
            p.arguments = args
            p.currentDirectoryURL = work
            p.standardInput = try FileHandle(forReadingFrom: input)
            p.standardOutput = try FileHandle(forWritingTo: outURL)
            p.standardError = try FileHandle(forWritingTo: errURL)
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = ClaudeLocator.searchPath(env: env)
            p.environment = env
            try p.run()
            let deadline = Date().addingTimeInterval(limit)
            while p.isRunning {
                if Date() > deadline { p.terminate(); throw Failure.timeout }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let out = (try? Data(contentsOf: outURL)) ?? Data()
            guard p.terminationStatus == 0 else {
                // Claude Code prints some failures as the JSON result on standard output.
                if (try? InsightsParser.parse(out, model: "", source: "", now: .now())) != nil { return out }
                let err = String(decoding: (try? Data(contentsOf: errURL)) ?? Data(), as: UTF8.self)
                let tail = String((err.isEmpty ? String(decoding: out, as: UTF8.self) : err).suffix(400))
                throw Failure.exit(p.terminationStatus, tail.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return out
        }.value
    }
}

/// Finds the `claude` executable. A Mac app does not get the shell PATH, so
/// it looks in the usual install places too.
public enum ClaudeLocator {
    public static func candidates(env: [String: String], home: URL) -> [URL] {
        var out: [URL] = []
        if let path = env["ANNOTATE_CLAUDE_PATH"], !path.isEmpty {
            out.append(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        }
        for dir in (env["PATH"] ?? "").split(separator: ":") {
            out.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("claude"))
        }
        for rel in [".claude/local/claude", ".local/bin/claude", ".npm-global/bin/claude", ".bun/bin/claude",
                    ".volta/bin/claude"] {
            out.append(home.appendingPathComponent(rel))
        }
        out += ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"].map { URL(fileURLWithPath: $0) }
        return out
    }

    public static func find(env: [String: String] = ProcessInfo.processInfo.environment,
                            home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        candidates(env: env, home: home).first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// PATH for the child, so that a `claude` script finds `node`.
    static func searchPath(env: [String: String]) -> String {
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let have = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        return (have + extra.filter { !have.contains($0) }).joined(separator: ":")
    }
}

/// Makes and saves the insights of one session.
public enum InsightsMaker {
    /// True when the session has words or ink and its insights are missing or stale.
    public static func needsInsights(folder: URL) -> Bool {
        guard let manifest = try? SessionStore.load(folder: folder) else { return false }
        let transcript = (try? SessionStore.loadTranscript(folder: folder)) ?? []
        guard !transcript.isEmpty || !manifest.moments.isEmpty else { return false }
        let source = SessionInsights.fingerprint(manifest: manifest, transcript: transcript)
        return SessionInsights.load(folder: folder)?.source != source
    }

    /// The prompt of a session folder.
    public static func prompt(folder: URL) throws -> (prompt: String, source: String) {
        let data = try Data(contentsOf: folder.appendingPathComponent(SessionStore.manifestName))
        let manifest = try AnnotateJSON.decoder().decode(SessionManifest.self, from: data)
        let meeting = try? AnnotateJSON.decoder().decode(MeetingFields.self, from: data).meeting
        let transcript = (try? SessionStore.loadTranscript(folder: folder)) ?? []
        let people = (meeting?.participants ?? []).filter { $0.isSelf != true }.compactMap { $0.name ?? $0.email }
        return (InsightsPrompt.make(manifest: manifest, transcript: transcript, meetingTitle: meeting?.title, people: people),
                SessionInsights.fingerprint(manifest: manifest, transcript: transcript))
    }

    @discardableResult
    public static func make(folder: URL, runner: ClaudeCodeRunner) async throws -> SessionInsights {
        let (prompt, source) = try self.prompt(folder: folder)
        let out = try await runner.run(prompt: prompt)
        let insights = try InsightsParser.parse(out, model: runner.model.rawValue, source: source, now: .now())
        try insights.save(folder: folder)
        return insights
    }
}
