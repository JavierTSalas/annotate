import Foundation

/// A read-only Model Context Protocol server over stdio.
///
/// Transport: one JSON-RPC 2.0 message per line on stdin and stdout.
/// Nothing else is printed on stdout. The server never writes to a session.
///
/// Tools: `list_sessions`, `read_session`, `list_moments`, `read_moment`
/// (with the screenshot as an image), `read_transcript`.
public final class MCPServer: Sendable {
    public static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    public let root: URL
    public let scaler: ImageScaling
    public let maxImageEdge: Int

    public init(root: URL, scaler: ImageScaling = NoImageScaling(), maxImageEdge: Int = 1568) {
        self.root = root
        self.scaler = scaler
        self.maxImageEdge = maxImageEdge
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
            let asked = params["protocolVersion"]?.stringValue ?? ""
            let version = Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0]
            return result(id: id, [
                "protocolVersion": .string(version),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "annotate", "title": "Annotate", "version": .string(AnnotateVersion.current)],
                "instructions": .string(Self.instructions),
            ])
        case "ping":
            return result(id: id, [:])
        case "tools/list":
            return result(id: id, ["tools": .array(Self.tools)])
        case "tools/call":
            guard let name = params["name"]?.stringValue else {
                return errorObject(id: id, code: -32602, message: "tools/call needs a tool name")
            }
            guard Self.tools.contains(where: { $0["name"]?.stringValue == name }) else {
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
    session day (04:52), or a video offset (+00:03:14). Every tool is read-only.
    """

    static func tool(_ name: String, _ title: String, _ description: String, _ properties: [String: JSONValue],
                     required: [String] = []) -> JSONValue {
        [
            "name": .string(name), "title": .string(title), "description": .string(description),
            "inputSchema": ["type": "object", "properties": .object(properties),
                            "required": .array(required.map { .string($0) }), "additionalProperties": false],
            "annotations": ["readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
        ]
    }

    static let sessionArg: JSONValue = ["type": "string", "description": "Session folder name, a unique part of it, a word of the title, a path, or \"latest\"."]
    static let timeArg = "UTC (2026-12-17T04:52:13Z), clock time on the session day (04:52), or video offset (+00:03:14)."

    static let tools: [JSONValue] = [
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
    ]

    func call(_ name: String, _ args: JSONValue) -> JSONValue {
        do {
            switch name {
            case "list_sessions": return try listSessions()
            case "read_session": return try readSession(args)
            case "list_moments": return try listMoments(args)
            case "read_moment": return try readMoment(args)
            case "read_transcript": return try readTranscript(args)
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

    private func session(_ args: JSONValue) throws -> AgentSession {
        guard let ref = args["session"]?.stringValue, !ref.isEmpty else { throw MissingArgument(name: "session") }
        return try AgentSession.open(ref, root: root)
    }

    private func time(_ args: JSONValue, _ key: String, _ s: AgentSession) throws -> UTCStamp? {
        guard let raw = args[key]?.stringValue, !raw.isEmpty else { return nil }
        return try s.resolve(raw)
    }

    private func listSessions() throws -> JSONValue {
        let rows = AgentSession.list(root: root)
        let text = rows.isEmpty ? "No sessions in \(root.path)." : rows.map {
            "\($0.id) · \($0.moments) moments · \($0.recordings) recordings · transcript \($0.transcript ? "yes" : "no")"
        }.joined(separator: "\n")
        return ok(text, structured: ["sessions": try JSONValue.encode(rows)])
    }

    private func readSession(_ args: JSONValue) throws -> JSONValue {
        let s = try session(args)
        var o = AgentExport.Options()
        o.includeTranscript = args["include_transcript"]?.boolValue ?? true
        let b = try AgentExport.bundle(s, options: o)
        return ok(AgentExport.markdown(b), structured: try JSONValue.encode(b))
    }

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
        var lines = ["Moment \(entry.number) of \(s.manifest.moments.count) in \(s.manifest.id)",
                     "Drawn \(entry.startedAt.rfc3339) to \(entry.endedAt.rfc3339) (\(entry.mode.rawValue) mode)"]
        if let v = entry.videoClock, let r = entry.recording { lines.append("Video: \(v) into \(r)") }
        lines.append("Ink: \(entry.ink)")
        if !entry.shapes.isEmpty { lines.append("Shapes: \(entry.shapes)") }
        if let img = entry.image { lines.append("Screenshot: \(img.file)") }
        if entry.saidAround.isEmpty {
            lines.append(s.transcript.isEmpty ? "No transcript yet." : "Nothing was said around this moment.")
        } else {
            lines.append("Said around it:")
            lines += entry.saidAround.map { "[\($0.clock)] \($0.speaker.rawValue): \($0.text)" }
        }
        var extra: [JSONValue] = []
        if args["include_image"]?.boolValue ?? true, let url = s.screenshotURL(m), let data = try? Data(contentsOf: url) {
            let png = scaler.scale(png: data, maxLongEdge: maxImageEdge) ?? data
            extra.append(["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"])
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
        let lines = s.transcript(from: from, to: to).map(AgentExport.line)
        let text: String
        if s.transcript.isEmpty { text = "This session has no transcript yet." }
        else if lines.isEmpty { text = "No transcript lines in that window." }
        else { text = lines.map { "[\($0.clock) +\(SessionMarkdown.clock($0.offsetMs))] \($0.speaker.rawValue): \($0.text)" }.joined(separator: "\n") }
        return ok(text, structured: ["lines": try JSONValue.encode(lines)])
    }
}
