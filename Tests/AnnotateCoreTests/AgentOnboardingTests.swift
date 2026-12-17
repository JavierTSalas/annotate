import XCTest
@testable import AnnotateCore

/// Agent onboarding: Connect and Disconnect for each agent format in a temp HOME,
/// the handshake, the four guide steps, and the Work tab logic.
/// Nothing here reads or writes the real HOME, sessions folder or dictionary.
final class AgentOnboardingTests: XCTestCase {
    private var base: URL!
    private var home: URL!
    private var apps: URL!
    private let tool = URL(fileURLWithPath: "/Applications/Annotate.app/Contents/Helpers/annotate")

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-onboarding-\(UUID().uuidString)")
        home = base.appendingPathComponent("home")
        apps = base.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    /// No PATH and no override: no agent command line is found, so every change is a file edit.
    private func connector(env: [String: String] = ["PATH": ""]) -> AgentConnector {
        AgentConnector(tool: tool, home: home, applications: [apps], env: env)
    }

    private func read(_ client: AgentClient) -> String {
        (try? String(contentsOf: client.configFile(home: home), encoding: .utf8)) ?? ""
    }

    // MARK: Connect

    func testNothingInstalledShowsNotInstalledAndWritesNothing() {
        let c = connector()
        for client in AgentClient.allCases {
            XCTAssertEqual(c.state(client), .notInstalled, client.label)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path), [], "a state check writes nothing")
    }

    func testAnAppInApplicationsCountsAsInstalled() throws {
        try FileManager.default.createDirectory(at: apps.appendingPathComponent("Cursor.app"), withIntermediateDirectories: true)
        XCTAssertEqual(connector().state(.cursor), .notConnected)
        XCTAssertEqual(connector().state(.vscode), .notInstalled)
    }

    func testConnectAndDisconnectKeepTheOtherServersOfAJSONConfig() throws {
        let c = connector()
        for client in [AgentClient.cursor, .claudeDesktop, .claudeCode, .vscode] {
            let file = client.configFile(home: home)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let key = client == .vscode ? "servers" : "mcpServers"
            try #"{"theme": "dark", "\#(key)": {"other": {"command": "/bin/other", "args": ["x"]}}}"#
                .write(to: file, atomically: true, encoding: .utf8)

            let change = c.connectChange(client)
            XCTAssertEqual(change.kind, .file(file), client.label)
            XCTAssertTrue(change.summary.contains("annotate"), change.summary)
            try c.apply(change)
            XCTAssertEqual(c.state(client), .connected(readOnly: false), client.label)

            let json = try XCTUnwrap(JSONValue.parse(read(client)))
            XCTAssertEqual(json["theme"]?.stringValue, "dark")
            XCTAssertEqual(json[key]?["other"]?["command"]?.stringValue, "/bin/other")
            XCTAssertEqual(json[key]?["annotate"]?["command"]?.stringValue, tool.path)
            XCTAssertEqual(json[key]?["annotate"]?["args"], ["mcp"])
            XCTAssertEqual(json[key]?["annotate"]?["type"]?.stringValue, client == .vscode ? "stdio" : nil)

            try c.apply(c.disconnectChange(client))
            let after = try XCTUnwrap(JSONValue.parse(read(client)))
            XCTAssertNil(after[key]?["annotate"], client.label)
            XCTAssertEqual(after[key]?["other"]?["command"]?.stringValue, "/bin/other", "Disconnect removes exactly that entry")
            XCTAssertEqual(c.state(client), .notConnected)
        }
    }

    func testReadOnlyConnectAddsTheFlag() throws {
        let c = connector()
        try c.apply(c.connectChange(.cursor, readOnly: true), readOnly: true)
        XCTAssertEqual(c.state(.cursor), .connected(readOnly: true))
        XCTAssertTrue(c.snippet(.cursor, readOnly: true).contains("--read-only"))
    }

    func testAConfigThatDoesNotParseIsLeftAlone() throws {
        let file = AgentClient.vscode.configFile(home: home)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let jsonc = "{\n  // my servers\n  \"servers\": {}\n}\n"
        try jsonc.write(to: file, atomically: true, encoding: .utf8)
        let c = connector()
        XCTAssertThrowsError(try c.apply(c.connectChange(.vscode)))
        XCTAssertEqual(read(.vscode), jsonc)
    }

    func testCodexTOMLKeepsEveryOtherLine() throws {
        let file = AgentClient.codex.configFile(home: home)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let before = """
        model = "gpt-5"

        [mcp_servers.other]
        command = "other"
        args = ["serve"]

        [profiles.fast]
        model = "mini"

        """
        try before.write(to: file, atomically: true, encoding: .utf8)
        let c = connector()
        XCTAssertEqual(c.state(.codex), .notConnected)
        try c.apply(c.connectChange(.codex))
        let text = read(.codex)
        XCTAssertTrue(text.contains("[mcp_servers.annotate]\ncommand = \"\(tool.path)\"\nargs = [\"mcp\"]"), text)
        XCTAssertTrue(text.contains("[profiles.fast]\nmodel = \"mini\""))
        XCTAssertEqual(c.state(.codex), .connected(readOnly: false))

        try c.apply(c.disconnectChange(.codex))
        XCTAssertEqual(read(.codex).trimmingCharacters(in: .whitespacesAndNewlines), before.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(c.state(.codex), .notConnected)
    }

    func testClaudeCodeUsesItsOwnCommandWhenItIsThere() throws {
        let bin = base.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let claude = bin.appendingPathComponent("claude")
        try "#!/bin/sh\nexit 0\n".write(to: claude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let c = connector(env: ["PATH": "", "ANNOTATE_CLAUDE_PATH": claude.path])
        XCTAssertEqual(c.state(.claudeCode), .notConnected)

        let change = c.connectChange(.claudeCode)
        XCTAssertEqual(change.kind, .command(executable: claude, arguments: ["mcp", "add", "--scope", "user", "annotate", "--", tool.path, "mcp"]))
        XCTAssertEqual(change.detail, "claude mcp add --scope user annotate -- \(tool.path) mcp")
        var ran: [[String]] = []
        try c.apply(change) { _, args in ran.append(args); return (0, "") }
        try c.apply(c.disconnectChange(.claudeCode)) { _, args in ran.append(args); return (0, "") }
        XCTAssertEqual(ran.last, ["mcp", "remove", "--scope", "user", "annotate"])
        XCTAssertThrowsError(try c.apply(change) { _, _ in (1, "Error: something\nMCP server annotate already exists") }) { error in
            XCTAssertEqual((error as? AgentConnector.Failure)?.description, "MCP server annotate already exists")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: AgentClient.claudeCode.configFile(home: home).path),
                       "with the command there, Annotate does not write ~/.claude.json itself")
    }

    func testShellQuotesAPathWithASpace() {
        XCTAssertEqual(AgentConnector.shell(["claude", "--", "/Applications/My Apps/annotate", "mcp"]),
                       "claude -- '/Applications/My Apps/annotate' mcp")
    }

    func testHandshakeCountsTheTools() throws {
        let fake = base.appendingPathComponent("fake-server.sh")
        try """
        #!/bin/sh
        read a; read b; read c
        echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}'
        echo '{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"a"},{"name":"b"},{"name":"c"}]}}'
        """.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        XCTAssertEqual(try AgentConnector.handshake(command: fake, arguments: ["mcp"]), 3)

        let silent = base.appendingPathComponent("silent.sh")
        try "#!/bin/sh\nexit 0\n".write(to: silent, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: silent.path)
        XCTAssertThrowsError(try AgentConnector.handshake(command: silent, arguments: [], timeout: 1))
    }

    // MARK: The guide

    func testTheGuideWalksTheFourStepsAndEveryStepCanBeSkipped() {
        var g = DemoGuide()
        XCTAssertEqual(g.step, .look)
        g.next()
        XCTAssertEqual(g.step, .connect, "skip")
        g.go(.look)
        g.didLook()
        XCTAssertTrue(g.isDone(.look))
        XCTAssertEqual(g.step, .connect)
        g.setConnected(true)
        XCTAssertTrue(g.isDone(.connect))
        let asked = Date(timeIntervalSince1970: 1_000)
        g.didAsk(at: asked)
        XCTAssertEqual(g.step, .watch)
        XCTAssertNil(g.hint(now: asked.addingTimeInterval(44)))
        XCTAssertEqual(g.hint(now: asked.addingTimeInterval(46)), .permission)

        var p = DemoProgress()
        p.done = [.read]
        g.update(p)
        XCTAssertNil(g.hint(now: asked.addingTimeInterval(120)), "a sign of the agent ends the hint")
        p.done = DemoProgress.Check.allCases
        XCTAssertTrue(g.update(p), "the update that completes the demo says so once")
        XCTAssertFalse(g.update(p))
        XCTAssertTrue(g.isComplete)
    }

    func testTheHintSaysWhatToDo() {
        var g = DemoGuide()
        let asked = Date(timeIntervalSince1970: 0)
        g.didAsk(at: asked)
        XCTAssertEqual(g.hint(now: asked.addingTimeInterval(50)), .notConnected)
        XCTAssertTrue(DemoGuide.Hint.notConnected.text.contains("Which Annotate tools do you have?"))
        g.runFailure = "Not logged in"
        XCTAssertEqual(g.hint(now: asked), .runFailed("Not logged in"), "a failed run shows at once")
    }

    func testAnAgentThatStartsWithoutTheGuideMovesItToTheChecks() {
        var g = DemoGuide()
        var p = DemoProgress()
        p.done = [.read]
        g.update(p)
        XCTAssertEqual(g.step, .watch)
        XCTAssertTrue(g.isDone(.ask))
    }

    func testAgentNamesAndTheLiveLine() {
        XCTAssertEqual(AgentNames.label("claude-code"), "Claude Code")
        XCTAssertEqual(AgentNames.label("my-agent"), "My Agent")
        XCTAssertEqual(AgentNames.label(nil), "Your agent")
        XCTAssertEqual(AgentNames.activityLine(agent: "claude-code", tool: "read_moment", moment: 3), "Claude Code · reading moment 3…")
    }

    // MARK: The Work tab

    func testTheWorkTabGroupsFiltersAndRecordsChangesByMe() throws {
        let root = base.appendingPathComponent("sessions")
        let folder = try DemoSession.add(root: root, startedAt: UTCStamp("2026-12-17T16:00:00.000Z")!)
        let s = try AgentSession(folder: folder)
        let moments = s.manifest.moments
        let t0 = UTCStamp("2026-12-17T17:00:00.000Z")!
        for (i, m) in moments.enumerated() {
            var item = WorkStore.NewItem(title: "Item \(i + 1)")
            item.moment = m.id
            item.themes = i == 0 ? ["finance"] : ["ui"]
            item.by = "claude-code"
            _ = try WorkStore.add(item, to: s, now: t0)
        }
        let before = WorkStore.load(s)
        XCTAssertEqual(WorkBoard.sections(before).flatMap(\.items).count, 4)
        XCTAssertEqual(WorkBoard.sections(before, filter: .init(theme: "finance")).flatMap(\.items).map(\.title), ["Item 1"])
        XCTAssertEqual(WorkBoard.openCount(before), 4)

        _ = try WorkBoard.setStatus(.done, item: "A2", in: folder, now: t0.advanced(byMilliseconds: 1_000))
        _ = try WorkBoard.rename(item: "A3", to: "  Better title ", in: folder)
        _ = try WorkBoard.addNote("Check with Otto", item: "A4", in: folder)
        XCTAssertThrowsError(try WorkBoard.rename(item: "A3", to: " ", in: folder))
        let after = WorkStore.load(s)
        XCTAssertEqual(after.items[1].status, .done)
        XCTAssertEqual(after.items[1].notes.last?.by, "me")
        XCTAssertEqual(after.items[2].title, "Better title")
        XCTAssertEqual(after.items[3].notes.last?.text, "Check with Otto")
        XCTAssertEqual(WorkBoard.openCount(after), 3)
        XCTAssertEqual(WorkBoard.sections(after, filter: .init(status: .done)).flatMap(\.items).map(\.id), ["A2"])
        XCTAssertEqual(WorkBoard.changed(from: before, to: after), ["A2", "A3", "A4"])
        XCTAssertEqual(WorkBoard.changed(from: nil, to: after), [], "the first load fades nothing")
    }

    func testWorkingShowsTheAgentForThirtySeconds() throws {
        let folder = base.appendingPathComponent("s")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date()
        var session = AgentActivity.Session()
        session.lastWrite = .init(at: UTCStamp(date: now.addingTimeInterval(-5)), client: "claude-code", tool: "add_action_item")
        XCTAssertEqual(WorkBoard.working(folder: folder, activity: session, work: nil, now: now), "Claude Code")
        XCTAssertNil(WorkBoard.working(folder: folder, activity: session, work: nil, now: now.addingTimeInterval(40)))
    }

    func testFinishedLine() {
        var w = SessionWork(session: "x")
        let t = UTCStamp("2026-12-17T17:00:00.000Z")!
        for i in 1...4 {
            w.items.append(.init(id: "A\(i)", title: "t", detail: nil, status: i == 4 ? .open : .done, at: t, videoOffsetMs: nil,
                                 recording: nil, moment: nil, screenshot: nil, screen: nil, themes: [], priority: nil, owner: nil,
                                 createdAt: t, updatedAt: t, createdBy: nil, notes: i == 4 ? [.init(at: t, by: nil, text: "?")] : []))
        }
        XCTAssertEqual(WorkBoard.finishedLine(w, agent: "claude-code"), "Claude Code finished: 4 items, 1 open question")
    }
}
