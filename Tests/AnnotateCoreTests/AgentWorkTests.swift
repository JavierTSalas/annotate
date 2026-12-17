import XCTest
@testable import AnnotateCore

/// Agent work: action items, status, work log, summary, timeline.
final class AgentWorkTests: XCTestCase {
    private var root: URL!
    private let start = UTCStamp("2026-12-17T04:48:59.120Z")!
    private let now = UTCStamp("2026-12-17T06:00:00.000Z")!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-work-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = try SessionSimulator.run(root: root, startedAt: start, title: "Weekly sync")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func session() throws -> AgentSession { try AgentSession.open("weekly", root: root) }

    func testItemsStatusLogAndSummary() throws {
        let s = try session()
        var n = WorkStore.NewItem(title: "  Explain the forecast jump ")
        n.moment = "1"
        n.themes = ["Forecast", "data", "forecast", " "]
        n.screen = .init(app: "Google Chrome", url: "https://sheets.example.com/f?tab=2", name: "Forecast sheet")
        n.by = "agent-a"
        let a1 = try WorkStore.add(n, to: s, now: now)
        XCTAssertEqual(a1.id, "A1")
        XCTAssertEqual(a1.title, "Explain the forecast jump")
        XCTAssertEqual(a1.at.rfc3339, "2026-12-17T04:49:06.720Z")
        XCTAssertEqual(a1.videoOffsetMs, 6_600)
        XCTAssertEqual(a1.screenshot, "moments/2026-12-17T04-49-06.720Z.png")
        XCTAssertEqual(a1.themes, ["forecast", "data"])

        var n2 = WorkStore.NewItem(title: "Break down hosting costs")
        n2.at = try s.resolve("+00:00:25")
        n2.themes = ["costs"]
        let a2 = try WorkStore.add(n2, to: s, now: now)
        XCTAssertEqual(a2.id, "A2")
        XCTAssertNil(a2.screenshot)

        var c = WorkStore.ItemChange()
        c.status = .done
        c.note = "Fixed the formula."
        c.screen = .init(window: "Forecast – Sheets")
        c.addThemes = ["bug"]
        let done = try WorkStore.change("a1", c, in: s, now: now.advanced(byMilliseconds: 1000))
        XCTAssertEqual(done.status, .done)
        XCTAssertEqual(done.notes.map(\.text), ["Status open → done. Fixed the formula."])
        XCTAssertEqual(done.screen?.app, "Google Chrome")
        XCTAssertEqual(done.screen?.window, "Forecast – Sheets")
        XCTAssertEqual(done.themes, ["forecast", "data", "bug"])

        _ = try WorkStore.log(.fix, "Fixed row 12", items: ["a1"], link: "https://example.com/pr/1", in: s, now: now)
        XCTAssertThrowsError(try WorkStore.log(.fix, "x", items: ["A9"], in: s))
        XCTAssertThrowsError(try WorkStore.change("A9", c, in: s))
        XCTAssertThrowsError(try WorkStore.add(WorkStore.NewItem(title: "No time"), to: s))
        _ = try WorkStore.setSummary("Forecast reviewed. Costs open.", in: s, now: now)

        let w = WorkStore.load(try session())
        XCTAssertEqual(w.counts, .init(open: 1, inProgress: 0, done: 1, wontDo: 0))
        XCTAssertEqual(w.log.first?.items, ["A1"])
        XCTAssertEqual(w.grouped(by: .screen).map(\.key), ["Forecast sheet", "Unknown screen"])
        XCTAssertEqual(w.grouped(by: .theme).map(\.key), ["forecast", "data", "bug", "costs"])
        XCTAssertEqual(w.grouped(by: .status).map(\.key), ["open", "done"])
        XCTAssertEqual(w.grouped(by: .minute).map(\.key), ["04:49Z"])

        let md = try String(contentsOf: s.folder.appendingPathComponent("WORK.md"), encoding: .utf8)
        XCTAssertTrue(md.contains("### Forecast sheet"))
        XCTAssertTrue(md.contains("URL: <https://sheets.example.com/f?tab=2>"))
        XCTAssertTrue(md.contains("- [x] **A1** 04:49:06Z (video 00:00:06) Explain the forecast jump · done · #forecast #data #bug"))
        XCTAssertTrue(md.contains("Forecast reviewed. Costs open."))
        XCTAssertFalse(FileManager.default.fileExists(atPath: s.folder.appendingPathComponent(".work.lock").path))
        // The session still verifies with work files in it.
        XCTAssertTrue(SessionVerifier.verify(folder: s.folder).isValid)
    }

    func testScreenGroupKey() {
        XCTAssertEqual(SessionWork.Screen(url: "https://a.b/c?x=1").groupKey, "https://a.b/c")
        XCTAssertEqual(SessionWork.Screen(app: "Figma", window: "Home").groupKey, "Figma · Home")
        XCTAssertEqual(SessionWork.Screen().groupKey, "Unknown screen")
    }

    func testParallelWritersKeepEveryItem() throws {
        let s = try session()
        let at = try s.resolve("04:49:30")
        DispatchQueue.concurrentPerform(iterations: 12) { i in
            var n = WorkStore.NewItem(title: "Item \(i)")
            n.at = at
            _ = try? WorkStore.add(n, to: s)
        }
        let ids = WorkStore.load(s).items.map(\.id)
        XCTAssertEqual(ids.count, 12)
        XCTAssertEqual(Set(ids).count, 12)
    }

    func testTimelineByMinute() throws {
        let s = try session()
        var n = WorkStore.NewItem(title: "Follow up on costs")
        n.at = try s.resolve("04:50:10")
        _ = try WorkStore.add(n, to: s)
        let rows = AgentTimeline.build(s, work: WorkStore.load(s))
        XCTAssertEqual(rows.map(\.clock), ["04:49Z", "04:50Z"])
        XCTAssertEqual(rows[0].moments.map(\.number), [1, 2])
        XCTAssertEqual(rows[0].moments[0].shapes, "circle, 2 marks")
        XCTAssertEqual(rows[0].said.count, 4)
        XCTAssertEqual(rows[1].items.map(\.id), ["A1"])
        let all = AgentTimeline.build(s, work: WorkStore.load(s), includeEmpty: true)
        XCTAssertEqual(all.map(\.clock), ["04:48Z", "04:49Z", "04:50Z"])
        XCTAssertTrue(AgentTimeline.markdown(rows).contains("![Moment 1](moments/2026-12-17T04-49-06.720Z.png)"))
        XCTAssertEqual(AgentTimeline.build(s, work: SessionWork(session: "x"), from: try s.resolve("04:50")).map(\.clock), [])
    }

    // MARK: MCP

    private func call(_ server: MCPServer, _ name: String, _ args: JSONValue) throws -> JSONValue {
        let msg: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(name), "arguments": args]]
        return try XCTUnwrap(JSONValue.parse(try XCTUnwrap(server.handle(msg.text())))?["result"])
    }

    private func text(_ r: JSONValue) -> String {
        guard case .array(let c)? = r["content"] else { return "" }
        return c.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    }

    func testMCPWorkFlow() throws {
        let server = MCPServer(root: root)
        _ = server.handle(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"claude-code","version":"2"}}}"#)
        XCTAssertTrue(text(try call(server, "read_timeline", ["session": "weekly"])).contains("## 04:49Z"))

        let added = try call(server, "add_action_item", [
            "session": "weekly", "moment": "04:49:05", "title": "Explain the forecast jump",
            "themes": ["forecast", "data"], "url": "https://sheets.example.com/f", "screen_name": "Forecast sheet",
        ])
        XCTAssertEqual(added["isError"], false)
        XCTAssertEqual(added["structuredContent"]?["id"], "A1")
        XCTAssertEqual(added["structuredContent"]?["created_by"], "claude-code")
        _ = try call(server, "add_action_item", ["session": "weekly", "at": "+00:00:25", "title": "Break down costs", "themes": "costs, bug"])

        let upd = try call(server, "update_action_item", ["session": "weekly", "id": "A1", "status": "in_progress", "note": "Looking at row 12"])
        XCTAssertEqual(upd["structuredContent"]?["status"], "in_progress")
        XCTAssertEqual(try call(server, "update_action_item", ["session": "weekly", "id": "A1", "status": "finished"])["isError"], true)
        XCTAssertEqual(try call(server, "log_work", ["session": "weekly", "kind": "fix", "text": "Fixed row 12", "items": ["A1"]])["isError"], false)
        XCTAssertEqual(try call(server, "set_summary", ["session": "weekly", "text": "Two items, one in progress."])["isError"], false)

        let open = try call(server, "list_action_items", ["session": "weekly", "status": "open", "group_by": "theme"])
        XCTAssertTrue(text(open).hasPrefix("1 of 2 items · open 1 · in progress 1"), text(open))
        XCTAssertTrue(text(open).contains("costs:"))
        let work = text(try call(server, "read_work", ["session": "weekly"]))
        XCTAssertTrue(work.contains("Two items, one in progress."))
        XCTAssertTrue(work.contains("**fix** by claude-code (A1): Fixed row 12"))
        XCTAssertTrue(text(try call(server, "read_timeline", ["session": "weekly"])).contains("[~] A1 Explain the forecast jump · Forecast sheet"))

        // Without a frame extractor, read_frame falls back to a moment screenshot.
        let plain = try call(server, "read_frame", ["session": "weekly", "at": "04:49:24"])
        XCTAssertTrue(text(plain).contains("Showing the screenshot of moment 2"), text(plain))
        XCTAssertEqual(plain["structuredContent"]?["source"], "moment")
        struct Frames: FrameExtracting {
            func frame(video: URL, offsetMs: Int64, maxLongEdge: Int) throws -> Data { Data("png@\(offsetMs)".utf8) }
        }
        let framed = MCPServer(root: root, frames: Frames())
        XCTAssertTrue(framed.tools.contains { $0["name"] == "read_frame" })
        // The simulated recording is an empty file: say so, and fall back to a moment screenshot.
        let empty = try call(framed, "read_frame", ["session": "weekly", "at": "04:49:45"])
        XCTAssertEqual(empty["isError"], true)
        XCTAssertTrue(text(empty).contains("is empty."), text(empty))
        let near = try call(framed, "read_frame", ["session": "weekly", "at": "04:49:24"])
        XCTAssertEqual(near["isError"], false)
        XCTAssertTrue(text(near).contains("Showing the screenshot of moment 2"), text(near))
        XCTAssertEqual(near["structuredContent"]?["source"], "moment")
        // A real file goes to the extractor.
        let rec = try session().folder.appendingPathComponent("recording_2026-12-17T04-49-00.120Z.mp4")
        try Data("not empty".utf8).write(to: rec)
        let f = try call(framed, "read_frame", ["session": "weekly", "at": "04:49:30.120"])
        XCTAssertTrue(text(f).contains("video 00:00:30.000"), text(f))
        XCTAssertEqual(f["structuredContent"]?["source"], "video")
        XCTAssertEqual(try call(framed, "read_frame", ["session": "weekly", "at": "04:40"])["isError"], true)

        // Read-only servers refuse work tools.
        let ro = MCPServer(root: root, readOnly: true)
        let refused = JSONValue.parse(ro.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"set_summary","arguments":{"session":"weekly","text":"x"}}}"#)!)
        XCTAssertEqual(refused?["error"]?["code"], -32602)
    }

    // MARK: Recorded screen

    /// Adds the screen data that the app records to the simulated session.
    private func addScreens() throws -> AgentSession {
        let folder = try session().folder
        var m = try SessionStore.load(folder: folder)
        let chrome = ScreenContext(app: "Google Chrome", bundleId: "com.google.Chrome", window: "Forecast - Sheets",
                                   url: "https://docs.google.com/spreadsheets/d/f")
        m.screens = [ScreenChange(at: UTCStamp("2026-12-17T04:49:00.500Z")!, ScreenContext(app: "Slides", window: "Q3")),
                     ScreenChange(at: UTCStamp("2026-12-17T04:49:04.000Z")!, chrome),
                     ScreenChange(at: UTCStamp("2026-12-17T04:50:05.000Z")!, ScreenContext(app: "Figma", window: "Billing"))]
        m.moments[1].screen = ScreenContext(app: "Google Chrome", window: "Costs - Sheets", url: "https://docs.google.com/spreadsheets/d/c")
        try AnnotateJSON.encoder().encode(m).write(to: folder.appendingPathComponent(SessionStore.manifestName))
        return try session()
    }

    func testRecordedScreenFillsItemsTimelineAndExport() throws {
        let s = try addScreens()
        XCTAssertEqual(s.screen(at: try s.resolve("04:49:02"))?.app, "Slides")
        XCTAssertEqual(s.screen(at: try s.resolve("04:49:05"))?.url, "https://docs.google.com/spreadsheets/d/f")
        XCTAssertEqual(s.screen(at: try s.resolve("04:49:24"))?.window, "Costs - Sheets") // the moment wins
        XCTAssertNil(s.screen(at: try s.resolve("04:48:59")))

        var n = WorkStore.NewItem(title: "Explain the jump")
        n.moment = "1"
        n.screen = .init(name: "Forecast sheet")
        let a1 = try WorkStore.add(n, to: s)
        XCTAssertEqual(a1.screen, .init(app: "Google Chrome", bundleId: "com.google.Chrome", window: "Forecast - Sheets",
                                        url: "https://docs.google.com/spreadsheets/d/f", name: "Forecast sheet"))
        var n2 = WorkStore.NewItem(title: "Costs")
        n2.moment = "2"
        n2.screen = .init(url: "https://example.com/override")
        XCTAssertEqual(try WorkStore.add(n2, to: s).screen?.url, "https://example.com/override")

        let rows = AgentTimeline.build(s, work: WorkStore.load(s))
        XCTAssertEqual(rows.map(\.clock), ["04:49Z", "04:50Z"])
        XCTAssertEqual(rows[0].screens.map { $0.app }, ["Slides", "Google Chrome"])
        XCTAssertEqual(rows[1].screens.map { $0.app }, ["Google Chrome", "Figma"])
        XCTAssertTrue(AgentTimeline.markdown(rows).contains("- On screen from 04:50:05Z: Figma · Billing"))

        let b = try AgentExport.bundle(s)
        XCTAssertEqual(b.moments[0].screen?.bundleId, "com.google.Chrome")
        XCTAssertEqual(b.moments[1].screen?.window, "Costs - Sheets")
        XCTAssertTrue(AgentExport.markdown(b).contains("- On screen: Google Chrome · Forecast - Sheets · https://docs.google.com/spreadsheets/d/f"))

        let server = MCPServer(root: root)
        let msg: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                              "params": ["name": "read_moment", "arguments": ["session": "weekly", "moment": "2"]]]
        XCTAssertTrue(server.handle(msg.text())!.contains("On screen: Google Chrome · Costs - Sheets"))
    }
}
