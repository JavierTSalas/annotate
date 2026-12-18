import Foundation
import XCTest
@testable import AnnotateCore

/// The follow-ups of the summary, for an agent: it sees them through the MCP server, marks
/// one as done, and puts the commit of its fix on it. The app shows the same state.
final class FollowUpTests: XCTestCase {
    private var root: URL!
    private let start = UTCStamp("2026-12-17T23:56:54.000Z")!
    private let now = UTCStamp("2026-12-18T00:30:00.000Z")!
    private let ink = "Fix the writing or ink input problem in Annotate"
    private let mail = "Write to Dana about the budget"
    private let commit = "https://github.com/acme/app/commit/abc1234"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-followups-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try SessionSimulator.run(root: root, startedAt: start, title: "Ink test")
        try SessionInsights(model: "test", generatedAt: now, source: "v1", summary: "Ink did not work.",
                            actionItems: [ink, mail]).save(folder: folder)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func session() throws -> AgentSession { try AgentSession.open("latest", root: root) }

    private func server(readOnly: Bool = false) -> MCPServer {
        let server = MCPServer(root: root, readOnly: readOnly)
        _ = server.handle(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"claude-code","version":"2"}}}"#)
        return server
    }

    private func call(_ server: MCPServer, _ name: String, _ args: JSONValue) throws -> JSONValue {
        let msg: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(name), "arguments": args]]
        return try XCTUnwrap(JSONValue.parse(try XCTUnwrap(server.handle(msg.text())))?["result"])
    }

    private func text(_ r: JSONValue) -> String {
        guard case .array(let c)? = r["content"] else { return "" }
        return c.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    }

    // MARK: The state

    func testFollowUpsOfTheSummaryAreOpenUntilAnItemSettlesThem() throws {
        let s = try session()
        let open = WorkStore.load(s).followUps(of: SessionInsights.load(folder: s.folder))
        XCTAssertEqual(open.map(\.id), ["F1", "F2"])
        XCTAssertEqual(open.map(\.text), [ink, mail])
        XCTAssertEqual(open.map(\.status), [.open, .open])
        XCTAssertEqual(open.map(\.item), [nil, nil])
        XCTAssertFalse(open[0].isSettled)

        XCTAssertEqual(SessionWork(session: "x").followUps(of: nil), [], "no summary, no follow-ups")
    }

    func testAdoptMakesOneItemForAFollowUpAndNeverTwo() throws {
        let s = try session()
        let item = try WorkStore.adopt(followUp: "F1", by: "claude-code", in: s, now: now)
        XCTAssertEqual(item.id, "A1")
        XCTAssertEqual(item.title, ink)
        XCTAssertEqual(item.followUp, ink)
        XCTAssertEqual(item.status, .open)
        XCTAssertEqual(item.at, s.manifest.startedAt)
        XCTAssertEqual(item.screen?.name, "From the summary")
        XCTAssertEqual(item.createdBy, "claude-code")
        // The same follow-up again, by its F id, by its text in another case, or by the id of its item.
        XCTAssertEqual(try WorkStore.adopt(followUp: "f1", by: nil, in: s, now: now).id, "A1")
        XCTAssertEqual(try WorkStore.adopt(followUp: "  " + ink.uppercased(), by: nil, in: s, now: now).id, "A1")
        XCTAssertEqual(WorkStore.load(s).items.count, 1)
        XCTAssertEqual(try WorkStore.adopt(followUp: "F2", by: nil, in: s, now: now).id, "A2")
        XCTAssertThrowsError(try WorkStore.adopt(followUp: "F3", by: nil, in: s, now: now)) {
            XCTAssertTrue(String(describing: $0).contains("No follow-up F3"), String(describing: $0))
        }
    }

    func testTheStateOfASettledFollowUpHasTheLinkOfTheFix() throws {
        let s = try session()
        let item = try WorkStore.adopt(followUp: "F1", by: "claude-code", in: s, now: now)
        var c = WorkStore.ItemChange()
        c.status = .done
        c.note = "The overlay takes the pen again."
        c.by = "claude-code"
        _ = try WorkStore.change(item.id, c, in: s, now: now)
        _ = try WorkStore.log(.fix, "The overlay takes the pen again.", items: [item.id], link: commit, by: "claude-code", in: s, now: now)

        let all = WorkStore.load(s).followUps(of: SessionInsights.load(folder: s.folder))
        XCTAssertEqual(all.map(\.id), ["A1", "F2"])
        XCTAssertEqual(all[0].status, .done)
        XCTAssertTrue(all[0].isSettled)
        XCTAssertEqual(all[0].item, "A1")
        XCTAssertEqual(all[0].link, commit)
        XCTAssertEqual(all[0].note, "The overlay takes the pen again.")
        XCTAssertEqual(all[0].by, "claude-code")
        XCTAssertEqual(all[1].status, .open)
    }

    func testAnItemIdStaysAndAFollowUpIdGetsItsItem() throws {
        let s = try session()
        XCTAssertEqual(try WorkStore.itemID("A7", in: s), "A7", "an item id is not checked here")
        XCTAssertTrue(WorkStore.load(s).items.isEmpty)
        XCTAssertEqual(try WorkStore.itemID("F2", by: "cli", in: s, now: now), "A1")
        XCTAssertEqual(try WorkStore.itemID("f2", in: s, now: now), "A1")
        XCTAssertEqual(WorkStore.load(s).items.map(\.followUp), [mail])
    }

    func testOldWorkFilesStillLoad() throws {
        // work.json of before has no `follow_up` key.
        let old = #"{"schema_version":1,"session":"s","items":[{"id":"A1","title":"T","status":"open","at":"2026-12-17T23:57:00.000Z","themes":[],"created_at":"2026-12-17T23:57:00.000Z","updated_at":"2026-12-17T23:57:00.000Z","notes":[]}],"log":[]}"#
        let work = try AnnotateJSON.decoder().decode(SessionWork.self, from: Data(old.utf8))
        XCTAssertNil(work.items[0].followUp)
    }

    // MARK: Through the MCP server

    func testAnAgentSeesTheFollowUpsOfTheSummary() throws {
        let server = server()
        let list = try call(server, "list_action_items", ["session": "latest"])
        XCTAssertEqual(list["isError"], false)
        XCTAssertTrue(text(list).contains("**F1** \(ink)"), text(list))
        XCTAssertTrue(text(list).contains("**F2** \(mail)"), text(list))
        XCTAssertTrue(text(list).contains("update_action_item"), "the reply says how to settle one: \(text(list))")
        XCTAssertEqual(list["structuredContent"]?["follow_ups"]?[0]?["id"], "F1")
        XCTAssertEqual(list["structuredContent"]?["follow_ups"]?[0]?["text"], .string(ink))
        XCTAssertEqual(list["structuredContent"]?["follow_ups"]?[0]?["status"], "open")

        // A filter that an open line of the summary cannot pass leaves them out.
        XCTAssertFalse(text(try call(server, "list_action_items", ["session": "latest", "status": "done"])).contains("F1"))
        XCTAssertFalse(text(try call(server, "list_action_items", ["session": "latest", "theme": "billing"])).contains("F1"))

        // The first read of a session names them too, with the summary.
        let read = text(try call(server, "read_session", ["session": "latest"]))
        XCTAssertTrue(read.contains("Ink did not work."), read)
        XCTAssertTrue(read.contains("**F1** \(ink)"), read)
        XCTAssertTrue(text(try call(server, "read_work", ["session": "latest"])).contains("**F1** \(ink)"))
    }

    func testAnAgentMarksAFollowUpDoneAndPutsItsCommitOnIt() throws {
        let server = server()
        let done = try call(server, "update_action_item", [
            "session": "latest", "id": "F1", "status": "done", "note": "The overlay takes the pen again.", "link": .string(commit),
        ])
        XCTAssertEqual(done["isError"], false, text(done))
        XCTAssertEqual(done["structuredContent"]?["id"], "A1")
        XCTAssertEqual(done["structuredContent"]?["status"], "done")
        XCTAssertEqual(done["structuredContent"]?["follow_up"], .string(ink))
        XCTAssertEqual(done["structuredContent"]?["link"], .string(commit))
        XCTAssertTrue(text(done).contains("A1"), text(done))
        XCTAssertTrue(text(done).contains(commit), text(done))

        // On disk: one item for the follow-up, done, and one fix with the link.
        let s = try session()
        let work = WorkStore.load(s)
        XCTAssertEqual(work.items.map(\.id), ["A1"])
        XCTAssertEqual(work.items[0].followUp, ink)
        XCTAssertEqual(work.items[0].status, .done)
        XCTAssertEqual(work.items[0].createdBy, "claude-code")
        XCTAssertEqual(work.log.count, 1)
        XCTAssertEqual(work.log[0].kind, .fix)
        XCTAssertEqual(work.log[0].items, ["A1"])
        XCTAssertEqual(work.log[0].link, commit)
        XCTAssertEqual(work.log[0].by, "claude-code")
        XCTAssertEqual(work.log[0].text, "The overlay takes the pen again.")
        let markdown = try String(contentsOf: s.folder.appendingPathComponent(SessionWork.markdownName), encoding: .utf8)
        XCTAssertTrue(markdown.contains(commit), markdown)

        // The next agent sees it as done, with the link. F1 is not offered as open any more.
        let list = try call(server, "list_action_items", ["session": "latest"])
        XCTAssertFalse(text(list).contains("**F1**"), text(list))
        XCTAssertTrue(text(list).contains("**A1**") && text(list).contains("fix <\(commit)>"), "the item line has the link of its fix: \(text(list))")
        XCTAssertTrue(text(list).contains("**F2** \(mail)"), text(list))
        XCTAssertEqual(list["structuredContent"]?["follow_ups"]?[0]?["id"], "A1")
        XCTAssertEqual(list["structuredContent"]?["follow_ups"]?[0]?["status"], "done")
        XCTAssertEqual(list["structuredContent"]?["follow_ups"]?[0]?["link"], .string(commit))
        XCTAssertTrue(text(try call(server, "read_work", ["session": "latest"])).contains(commit))

        // The old id still means the same follow-up: no second item.
        let again = try call(server, "update_action_item", ["session": "latest", "id": "F1", "note": "Checked in build 430."])
        XCTAssertEqual(again["structuredContent"]?["id"], "A1")
        XCTAssertEqual(WorkStore.load(s).items.count, 1)
        XCTAssertEqual(WorkStore.load(s).log.count, 1, "a change with no link logs no fix")
    }

    func testLogWorkTakesAFollowUpId() throws {
        let server = server()
        let logged = try call(server, "log_work", ["session": "latest", "kind": "fix", "text": "Mail sent.", "items": ["F2"], "link": "https://example.com/t/9"])
        XCTAssertEqual(logged["isError"], false, text(logged))
        let work = WorkStore.load(try session())
        XCTAssertEqual(work.items.map(\.followUp), [mail])
        XCTAssertEqual(work.log[0].items, ["A1"])
    }

    func testAWrongFollowUpIdSaysWhatExists() throws {
        let server = server()
        let bad = try call(server, "update_action_item", ["session": "latest", "id": "F9", "status": "done"])
        XCTAssertEqual(bad["isError"], true)
        XCTAssertTrue(text(bad).contains("No follow-up F9"), text(bad))
        XCTAssertTrue(text(bad).contains("F1"), "names the ones that exist: \(text(bad))")
        XCTAssertTrue(WorkStore.load(try session()).items.isEmpty)
    }

    func testAReadOnlyServerShowsFollowUpsAndChangesNothing() throws {
        let ro = server(readOnly: true)
        XCTAssertTrue(text(try call(ro, "list_action_items", ["session": "latest"])).contains("**F1** \(ink)"))
        let refused = JSONValue.parse(try XCTUnwrap(ro.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"update_action_item","arguments":{"session":"latest","id":"F1","status":"done"}}}"#)))
        XCTAssertEqual(refused?["error"]?["code"], -32602)
        XCTAssertFalse(FileManager.default.fileExists(atPath: WorkStore.url(try session().folder).path))
    }

    func testTheToolListTellsAnAgentAboutFollowUpsAndLinks() throws {
        let server = server()
        let tools = try XCTUnwrap(JSONValue.parse(try XCTUnwrap(server.handle(#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#)))?["result"]?["tools"])
        guard case .array(let list) = tools else { return XCTFail("no tools") }
        let update = try XCTUnwrap(list.first { $0["name"] == "update_action_item" })
        XCTAssertNotNil(update["inputSchema"]?["properties"]?["link"], "update_action_item takes the link of the fix")
        XCTAssertTrue(update["description"]?.stringValue?.contains("F1") ?? false)
        let items = try XCTUnwrap(list.first { $0["name"] == "list_action_items" })
        XCTAssertTrue(items["description"]?.stringValue?.lowercased().contains("follow-up") ?? false)
    }
}
