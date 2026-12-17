import XCTest
@testable import AnnotateCore

/// Workstream J: agent export, time queries and the MCP server.
final class AgentTests: XCTestCase {
    private var root: URL!
    private var folder: URL!
    private let start = UTCStamp("2026-12-17T04:48:59.120Z")!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-agent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        folder = try SessionSimulator.run(root: root, startedAt: start, title: "Weekly sync")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func session() throws -> AgentSession { try AgentSession.open("weekly", root: root) }

    // MARK: Time

    func testTimeSpellings() throws {
        let m = try session().manifest
        func r(_ t: String) throws -> String { try AgentTime.resolve(t, in: m).rfc3339 }
        XCTAssertEqual(try r("2026-12-17T04:49:06.720Z"), "2026-12-17T04:49:06.720Z")
        XCTAssertEqual(try r("2026-12-17T04-49-06.720Z"), "2026-12-17T04:49:06.720Z")
        XCTAssertEqual(try r("04:49"), "2026-12-17T04:49:00.000Z")
        XCTAssertEqual(try r("04:49:06.7Z"), "2026-12-17T04:49:06.700Z")
        // Video offsets count from the recording start, 04:49:00.120.
        XCTAssertEqual(try r("+00:00:06.600"), "2026-12-17T04:49:06.720Z")
        XCTAssertEqual(try r("+00:25"), "2026-12-17T04:49:25.120Z")
        XCTAssertEqual(try r("+25s"), "2026-12-17T04:49:25.120Z")
        XCTAssertEqual(try r("+1500ms"), "2026-12-17T04:49:01.620Z")
        XCTAssertEqual(try r("video:00:00:25"), "2026-12-17T04:49:25.120Z")
        // A clock time well before the start is on the next day.
        XCTAssertEqual(try r("01:00"), "2026-12-18T01:00:00.000Z")
        XCTAssertThrowsError(try r("noon"))
        XCTAssertThrowsError(try r("25:00"))
        XCTAssertThrowsError(try r("+1:99"))
    }

    func testVideoOffsetNeedsARecording() throws {
        let m = SessionManifest(id: "x", startedAt: start)
        XCTAssertThrowsError(try AgentTime.resolve("+00:10", in: m)) {
            XCTAssertEqual($0 as? AgentTime.Failure, .noRecording("+00:10"))
        }
    }

    // MARK: Sessions and moments

    func testOpenByReference() throws {
        XCTAssertEqual(try AgentSession.open("latest", root: root).manifest.id, "2026-12-17T04-48-59Z weekly-sync")
        XCTAssertEqual(try AgentSession.open("2026-12-17T04-48", root: root).manifest.id, "2026-12-17T04-48-59Z weekly-sync")
        XCTAssertEqual(try AgentSession.open(folder.path, root: URL(fileURLWithPath: "/nonexistent")).manifest.id,
                       "2026-12-17T04-48-59Z weekly-sync")
        XCTAssertThrowsError(try AgentSession.open("standup", root: root))
        _ = try SessionSimulator.run(root: root, startedAt: start.advanced(byMilliseconds: 3_600_000), title: "Weekly sync")
        XCTAssertThrowsError(try AgentSession.open("weekly", root: root)) {
            guard case .ambiguous(_, let ids)? = $0 as? AgentSession.Failure else { return XCTFail("\($0)") }
            XCTAssertEqual(ids.count, 2)
        }
        XCTAssertEqual(AgentSession.list(root: root).first?.id, "2026-12-17T05-48-59Z weekly-sync")
    }

    func testMomentLookup() throws {
        let s = try session()
        XCTAssertEqual(try s.moment("2026-12-17T04-49-25.120Z").id, "2026-12-17T04-49-25.120Z")
        XCTAssertEqual(try s.moment("1").id, "2026-12-17T04-49-06.720Z")
        // Inside a burst, near a burst, and by video offset.
        XCTAssertEqual(try s.moment("04:49:05").id, "2026-12-17T04-49-06.720Z")
        XCTAssertEqual(try s.moment("04:49:20").id, "2026-12-17T04-49-25.120Z")
        XCTAssertEqual(try s.moment("+00:00:06").id, "2026-12-17T04-49-06.720Z")
        // A miss names the nearest moment.
        XCTAssertThrowsError(try s.moment("05:30")) {
            XCTAssertTrue(String(describing: $0).contains("Nearest: moment 2 at 04:49:25Z"), "\($0)")
        }
        XCTAssertEqual(s.moments(from: try s.resolve("04:49:10"), to: nil).map(\.id), ["2026-12-17T04-49-25.120Z"])
    }

    func testTranscriptWindow() throws {
        let s = try session()
        XCTAssertFalse(s.transcript.isEmpty)
        let lines = s.transcript(from: try s.resolve("+00:00:13"), to: try s.resolve("+00:00:22"))
        XCTAssertEqual(lines.map(\.speaker), [.others, .me])
        XCTAssertTrue(lines[1].text.contains("Hosting costs"))
    }

    func testShapes() throws {
        let s = try session()
        XCTAssertEqual(InkShapes.summary(s.manifest.moments[0].strokes), "circle, 2 marks")
        XCTAssertEqual(InkShapes.summary(s.manifest.moments[1].strokes), "underline")
        let vertical = Stroke(id: 9, points: [InkPoint(x: 0.5, y: 0.1), InkPoint(x: 0.51, y: 0.6)])
        XCTAssertEqual(InkShapes.classify(vertical), "vertical line")
        let zigzag = Stroke(id: 10, points: [0.1, 0.3, 0.1, 0.3, 0.1].enumerated().map {
            InkPoint(x: 0.1 + Double($0.offset) * 0.05, y: $0.element)
        })
        XCTAssertEqual(InkShapes.classify(zigzag), "scribble")
    }

    // MARK: Export

    func testExportBundle() throws {
        let out = root.appendingPathComponent("export")
        let b = try AgentExport.write(try session(), to: out)
        XCTAssertEqual(b.moments.count, 2)
        XCTAssertEqual(b.moments[0].videoClock, "00:00:06.600")
        XCTAssertEqual(b.moments[0].shapes, "circle, 2 marks")
        XCTAssertEqual(b.moments[0].image?.file, "images/2026-12-17T04-49-06.720Z.png")
        XCTAssertFalse(b.moments[0].saidAround.isEmpty)
        for name in ["bundle.json", "bundle.md", "images/2026-12-17T04-49-06.720Z.png"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent(name).path), name)
        }
        let decoded = try AnnotateJSON.decoder().decode(AgentBundle.self, from: Data(contentsOf: out.appendingPathComponent("bundle.json")))
        XCTAssertEqual(decoded, b)
        let md = try String(contentsOf: out.appendingPathComponent("bundle.md"), encoding: .utf8)
        XCTAssertTrue(md.contains("## Moment 1 · 04:49:06Z · video 00:00:06.600"))
        XCTAssertTrue(md.contains("![Moment 1](images/2026-12-17T04-49-06.720Z.png)"))
    }

    func testExportUsesTheScalerAndFilters() throws {
        struct Fake: ImageScaling {
            func scale(png: Data, maxLongEdge: Int) -> Data? { Data("scaled-\(maxLongEdge)".utf8) }
        }
        var o = AgentExport.Options()
        o.maxImageEdge = 800
        o.inlineImages = true
        o.includeTranscript = false
        o.from = try session().resolve("04:49:20")
        let b = try AgentExport.bundle(try session(), options: o, scaler: Fake())
        XCTAssertEqual(b.moments.map(\.number), [2])
        XCTAssertEqual(b.moments[0].image?.scaled, true)
        XCTAssertEqual(b.moments[0].image?.base64, Data("scaled-800".utf8).base64EncodedString())
        XCTAssertNil(b.transcript)
    }

    func testPNGSize() {
        var header: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]
        header += [0, 0, 0x0A, 0x00, 0, 0, 0x05, 0xA0] // 2560 x 1440
        XCTAssertEqual(PNGInfo.size(Data(header))?.width, 2560)
        XCTAssertEqual(PNGInfo.size(Data(header))?.height, 1440)
        XCTAssertNil(PNGInfo.size(Data("not a png at all, really".utf8)))
    }

    // MARK: MCP

    private func call(_ server: MCPServer, _ id: Int, _ method: String, _ params: JSONValue = [:]) throws -> JSONValue {
        let msg: JSONValue = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params]
        let reply = try XCTUnwrap(server.handle(msg.text()))
        XCTAssertFalse(reply.contains("\n"), "One message per line")
        let value = try XCTUnwrap(JSONValue.parse(reply))
        XCTAssertEqual(value["id"], .number(Double(id)))
        return value
    }

    private func tool(_ server: MCPServer, _ name: String, _ args: JSONValue) throws -> JSONValue {
        try XCTUnwrap(try call(server, 9, "tools/call", ["name": .string(name), "arguments": args])["result"])
    }

    private func text(_ result: JSONValue) -> String {
        guard case .array(let c)? = result["content"] else { return "" }
        return c.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    }

    func testMCPHandshake() throws {
        let server = MCPServer(root: root)
        let initReply = try call(server, 1, "initialize",
                                 ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]])
        XCTAssertEqual(initReply["result"]?["protocolVersion"], "2025-06-18")
        XCTAssertEqual(initReply["result"]?["serverInfo"]?["name"], "annotate")
        XCTAssertEqual(try call(server, 1, "initialize", ["protocolVersion": "1999-01-01"])["result"]?["protocolVersion"],
                       .string(MCPServer.protocolVersions[0]))
        XCTAssertNil(server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertEqual(try call(server, 2, "ping")["result"], [:])
        guard case .array(let tools)? = try call(server, 3, "tools/list")["result"]?["tools"] else { return XCTFail() }
        XCTAssertEqual(tools.compactMap { $0["name"]?.stringValue },
                       ["list_sessions", "read_session", "list_moments", "read_moment", "read_transcript",
                        "read_timeline", "read_frame", "read_work", "list_action_items",
                        "add_action_item", "update_action_item", "log_work", "set_summary"])
        let writers = tools.filter { $0["annotations"]?["readOnlyHint"] == false }.compactMap { $0["name"]?.stringValue }
        XCTAssertEqual(writers, ["add_action_item", "update_action_item", "log_work", "set_summary"])
        // Read-only mode leaves the work tools out.
        XCTAssertTrue(MCPServer(root: root, readOnly: true).tools.allSatisfy { $0["annotations"]?["readOnlyHint"] == true })
        XCTAssertEqual(try call(server, 4, "nope")["error"]?["code"], -32601)
        XCTAssertEqual(JSONValue.parse(server.handle("{oops")!)?["error"]?["code"], -32700)
        XCTAssertEqual(try call(server, 5, "tools/call", ["name": "write_file"])["error"]?["code"], -32602)
    }

    /// The acceptance question: what was circled, and what was said?
    func testMCPAnswersWhatWasCircledAndSaid() throws {
        let server = MCPServer(root: root)
        XCTAssertTrue(text(try tool(server, "list_sessions", [:])).contains("2026-12-17T04-48-59Z weekly-sync"))

        let r = try tool(server, "read_moment", ["session": "weekly", "moment": "04:49:05"])
        XCTAssertEqual(r["isError"], false)
        let t = text(r)
        XCTAssertTrue(t.contains("Shapes: circle, 2 marks"), t)
        XCTAssertTrue(t.contains("top right"), t)
        XCTAssertTrue(t.contains("This number in the top right is the one that worries me."), t)
        guard case .array(let content)? = r["content"] else { return XCTFail() }
        XCTAssertEqual(content.last?["type"], "image")
        XCTAssertEqual(content.last?["mimeType"], "image/png")
        let png = Data(base64Encoded: content.last?["data"]?.stringValue ?? "")
        XCTAssertNotNil(png)
        XCTAssertEqual(r["structuredContent"]?["id"], "2026-12-17T04-49-06.720Z")

        let miss = try tool(server, "read_moment", ["session": "weekly", "moment": "04:52"])
        XCTAssertEqual(miss["isError"], true)
        XCTAssertTrue(text(miss).contains("Nearest: moment 2"))

        let lines = text(try tool(server, "read_transcript", ["session": "weekly", "around": "+00:00:20", "window_seconds": 5]))
        XCTAssertTrue(lines.contains("Hosting costs doubled"), lines)
        XCTAssertTrue(text(try tool(server, "read_session", ["session": "latest"])).contains("## Moment 2"))
        XCTAssertTrue(text(try tool(server, "list_moments", ["session": "weekly", "from": "+00:00:20"])).hasPrefix("2. 04:49:25Z"))
        XCTAssertEqual(try tool(server, "read_moment", ["session": "weekly"])["isError"], true)
    }

    func testMCPRunLoop() {
        let server = MCPServer(root: root)
        var input = [#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, "", #"{"jsonrpc":"2.0","method":"x"}"#]
        var output: [String] = []
        server.run(readLine: { input.isEmpty ? nil : input.removeFirst() }, write: { output.append($0) })
        XCTAssertEqual(output, [#"{"id":1,"jsonrpc":"2.0","result":{}}"#])
    }
}
