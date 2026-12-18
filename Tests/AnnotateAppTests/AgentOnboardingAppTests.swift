import AnnotateCore
import AppKit
import SwiftUI
import XCTest
@testable import AnnotateApp

/// Agent onboarding in the window: the entries, the demo, the guide card, a scripted agent pass,
/// the Work tab and Settings › Agents.
///
/// Every file goes to a temporary folder: sessions, settings, support folder (dictionary,
/// agent activity) and the agent configs (`ANNOTATE_AGENT_HOME`). No real agent runs, nothing
/// reaches the Keychain or the general pasteboard, and no sound plays.
/// Set `ANNOTATE_SNAPSHOT_DIR` to keep the PNGs.
@MainActor
final class AgentOnboardingAppTests: XCTestCase {
    private var base: URL!
    private var root: URL!
    private var support: URL!
    private var defaults: UserDefaults!
    private var settings: SettingsStore!
    private static var keptWindows: [NSWindow] = []
    private static let variables = ["ANNOTATE_SETTINGS_FILE", "ANNOTATE_SUPPORT_DIR", "ANNOTATE_SESSIONS_ROOT", "ANNOTATE_AGENT_HOME"]
    private var saved: [(String, String?)] = []

    override func setUp() async throws {
        base = tempFolder()
        root = base.appendingPathComponent("sessions")
        support = base.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        saved = Self.variables.map { ($0, ProcessInfo.processInfo.environment[$0]) }
        setenv("ANNOTATE_SETTINGS_FILE", base.appendingPathComponent("settings.json").path, 1)
        setenv("ANNOTATE_SUPPORT_DIR", support.path, 1)
        setenv("ANNOTATE_SESSIONS_ROOT", root.path, 1)
        setenv("ANNOTATE_AGENT_HOME", base.appendingPathComponent("home").path, 1)
        settings = SettingsStore(url: base.appendingPathComponent("settings.json"))
        PosterStore.shared = PosterStore(folder: tempFolder())
        defaults = UserDefaults(suiteName: "annotate.tests.\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        Self.keptWindows = []
        // Other test classes see the variables as they were.
        for (name, value) in saved {
            if let value { setenv(name, value, 1) } else { unsetenv(name) }
        }
        try? FileManager.default.removeItem(at: base)
    }

    /// The window of a test, with the dictionary of the test folder. `ownDictionary` false gives it none.
    private func makeState(ownDictionary: Bool = true) async -> SessionsState {
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil), defaults: defaults)
        let store = ownDictionary ? DictionaryStore(url: support.appendingPathComponent("dictionary.json")) : nil
        let state = SessionsState(library: library, settings: settings, calendarAccess: nil, storageBackend: FakeStorage(), background: false,
                                  dictionaryStore: store)
        // No video in a test: the review shows the screenshots, as it does before the video is ready.
        state.demo.renderVideo = { _ in }
        state.demo.trash = { try FileManager.default.removeItem(at: $0) }
        await library.refresh()
        return state
    }

    /// A path as the file system names it: no trailing slash, /var and /private/var the same.
    private func resolved(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    private func waitFor(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), what)
    }

    // MARK: The demo

    func testAWindowWithNoStoreGivesTheDemoNoDictionary() async throws {
        let state = await makeState(ownDictionary: false)
        XCTAssertNil(state.demo.dictionary, "a test never reads or writes the real dictionary")
    }

    func testTheEmptyLibraryOffersTheDemoAndOneClickOpensItWithinBudget() async throws {
        let state = await makeState()
        XCTAssertTrue(state.library.allEntries.isEmpty)
        let host = host(SessionsRootView(state: state))
        try await keep(host, "agent-empty-library")
        // The app draws the four screens after launch, before any click.
        await DemoCenter.warmScreens()
        try? await Task.sleep(for: .milliseconds(250))

        let start = Date()
        state.startDemo()
        try await waitFor("the demo opens") { state.review?.entry.isDemo == true }
        host.layoutSubtreeIfNeeded()
        host.display()
        let ms = Date().timeIntervalSince(start) * 1000
        print(String(format: "Interaction add the demo: %.1f ms", ms))
        XCTAssertLessThan(ms, 200, "adding and opening the demo took \(Int(ms)) ms")

        let review = try XCTUnwrap(state.review)
        XCTAssertTrue(resolved(review.entry.folder).hasPrefix(resolved(root)), "the demo goes to the test folder, never the real one")
        XCTAssertEqual(review.tab, .work, "the demo opens on the Work tab")
        XCTAssertTrue(review.tabs.contains(.work))
        XCTAssertEqual(review.review.markers.count, 4)
        XCTAssertFalse(state.demo.showGuide, "the agent guide is closed until the person opens it")
        XCTAssertTrue(state.demo.exists)
        try await keep(host, "agent-guide-closed")
        // "Agent guide" in the header opens it.
        state.demo.showGuide = true
        try await keep(host, "agent-guide-look")
        // A narrow window: the guide stands beside the side panel, below the stage.
        try await keep(self.host(SessionsRootView(state: state), size: CGSize(width: 860, height: 820)), "agent-guide-look-narrow")
        // No side panel: the guide stands beside the stage.
        state.showTranscript = false
        try await keep(host, "agent-guide-look-no-panel")
        state.showTranscript = true

        // A second click opens the same demo, it does not add another.
        state.closeSession()
        state.startDemo()
        try await waitFor("the demo opens again") { state.review?.entry.isDemo == true }
        let demos = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(DemoSession.slug) }
        XCTAssertEqual(demos.count, 1)
    }

    func testTheGuideFollowsAScriptedAgentToTheEnd() async throws {
        let state = await makeState()
        let host = host(SessionsRootView(state: state))
        state.startDemo()
        try await waitFor("the demo opens") { state.review?.entry.isDemo == true }
        // The guide is closed by default; the person opens it to follow along.
        state.demo.showGuide = true
        let review = try XCTUnwrap(state.review)
        let folder = review.entry.folder

        // Step 1: a click on a moment.
        review.show(review.review.markers[0])
        XCTAssertTrue(state.demo.momentClicked)
        var guide = state.demo.guide(state.agentsModel)
        XCTAssertTrue(guide.isDone(.look))
        XCTAssertEqual(state.demo.shownStep(guide), .connect)
        try await keep(host, "agent-guide-connect")

        // Step 3: Copy goes to the pasteboard of the test, never the general one.
        state.demo.viewing = .ask
        try await keep(host, "agent-guide-ask")
        state.performGuide(AgentGuide.Action(id: .copyPrompt, title: "Copy the prompt"), step: .ask)
        XCTAssertEqual(Clipboard.board.string(forType: .string), DemoMeeting.prompt)
        XCTAssertNotEqual(Clipboard.board, NSPasteboard.general)
        XCTAssertEqual(state.demo.shownStep(state.demo.guide(state.agentsModel)), .watch)

        // Step 4: a scripted agent does the pass over JSON-RPC, with the test's own dictionary.
        try ScriptedAgent(root: root, support: support).run(on: folder, to: 7)
        await state.demo.poll()
        await review.work.check()
        guide = state.demo.guide(state.agentsModel)
        XCTAssertFalse(guide.isComplete)
        XCTAssertTrue(review.work.hasWork)
        XCTAssertEqual(review.work.working, "Claude Code", "mid-pass, the header says the agent is working")
        try await keep(host, "agent-work-mid-pass")

        try ScriptedAgent(root: root, support: support).run(on: folder, from: 7)
        await state.demo.poll()
        await review.work.check()
        guide = state.demo.guide(state.agentsModel)
        XCTAssertTrue(guide.isComplete, "checks: \(guide.checksLine)")
        XCTAssertNotNil(guide.finish)
        XCTAssertTrue(state.demo.celebrating)
        XCTAssertEqual(review.work.work?.items.count, 4)
        XCTAssertEqual(review.work.sections.count, 4, "one group for each screen")
        XCTAssertNil(review.work.working, "the summary ends the pass: no \"is working\" beside \"All 5 checks pass\"")
        try await keep(host, "agent-guide-done")

        // Reset puts the demo back: no work, the checks off.
        state.demo.reset()
        try await waitFor("the reset ends") { state.demo.progress?.done.isEmpty ?? true }
        XCTAssertFalse(FileManager.default.fileExists(atPath: WorkStore.url(folder).path))

        // Remove asks once, then the demo goes.
        state.performGuide(AgentGuide.Action(id: .removeDemo, title: "Remove the demo"), step: .watch)
        XCTAssertTrue(state.confirmRemoveDemo)
        state.removeDemo()
        try await waitFor("the demo goes") { !state.demo.exists }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertNil(state.review)
    }

    func testAPersonChangesAnItemAndTheFileSaysMe() async throws {
        let state = await makeState()
        state.startDemo()
        try await waitFor("the demo opens") { state.review?.entry.isDemo == true }
        let review = try XCTUnwrap(state.review)
        try ScriptedAgent(root: root, support: support).run(on: review.entry.folder)
        await review.work.check()
        let host = host(SessionsRootView(state: state))
        // The first draw of the window is not the change: let it end before the clock starts.
        try await settle(host)

        let start = Date()
        review.work.setStatus(.done, "A2")
        try await waitFor("the status changes") { review.work.work?.items.first { $0.id == "A2" }?.status == .done }
        host.layoutSubtreeIfNeeded()
        host.display()
        let ms = Date().timeIntervalSince(start) * 1000
        print(String(format: "Interaction change a status: %.1f ms", ms))
        XCTAssertLessThan(ms, 200)

        await review.work.saved()
        let saved = WorkStore.load(try AgentSession(folder: review.entry.folder))
        XCTAssertEqual(saved.items.first { $0.id == "A2" }?.notes.last?.by, "me")
        XCTAssertEqual(WorkBoard.openCount(saved), 3)
        review.work.filter.status = .done
        XCTAssertEqual(review.work.sections.flatMap(\.items).map(\.id), ["A2"])
    }

    func testTwoFastChangesNeverGoBack() async throws {
        let state = await makeState()
        state.startDemo()
        try await waitFor("the demo opens") { state.review?.entry.isDemo == true }
        let review = try XCTUnwrap(state.review)
        try ScriptedAgent(root: root, support: support).run(on: review.entry.folder)
        await review.work.check()
        XCTAssertEqual(review.work.work?.items.first { $0.id == "A3" }?.status, .open)

        review.work.setStatus(.done, "A2")
        review.work.setStatus(.done, "A3")
        var wentBack = false
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                if review.work.work?.items.first(where: { $0.id == "A3" })?.status != .done { wentBack = true }
                await review.work.check()
                await Task.yield()
            }
        }
        await review.work.saved()
        watcher.cancel()
        _ = await watcher.value
        XCTAssertFalse(wentBack, "A3 showed as open again while the save of A2 ended")
        let saved = WorkStore.load(try AgentSession(folder: review.entry.folder))
        XCTAssertEqual(saved.items.filter { $0.status == .done }.map(\.id), ["A2", "A3"])
    }

    /// The first draw of a session that already has agent work: the Work tab with its four groups,
    /// the summary and the guide. One click in the library, within the same 200 ms.
    func testOpeningASessionWithAgentWorkIsWithinBudget() async throws {
        let state = await makeState()
        state.startDemo()
        try await waitFor("the demo opens") { state.review?.entry.isDemo == true }
        let id = try XCTUnwrap(state.review).entry.id
        try ScriptedAgent(root: root, support: support).run(on: try XCTUnwrap(state.review).entry.folder)
        state.closeSession()
        await state.library.refresh()
        let host = host(SessionsRootView(state: state))
        try await settle(host)

        let start = Date()
        await state.open(id: id)
        try await waitFor("the session opens") { state.review?.entry.id == id }
        host.layoutSubtreeIfNeeded()
        host.display()
        let ms = Date().timeIntervalSince(start) * 1000
        print(String(format: "Interaction open a session with agent work: %.1f ms", ms))
        XCTAssertLessThan(ms, 200, "opening a session with agent work took \(Int(ms)) ms")

        let review = try XCTUnwrap(state.review)
        XCTAssertEqual(review.tab, .work)
        XCTAssertEqual(review.work.work?.items.count, 4)
        try await keep(host, "agent-work-reopened")
    }

    func testOpenItemsScopeCountsTheDemoWork() async throws {
        let state = await makeState()
        state.startDemo()
        try await waitFor("the demo opens") { state.review?.entry.isDemo == true }
        try ScriptedAgent(root: root, support: support).run(on: try XCTUnwrap(state.review).entry.folder)
        await state.library.refresh()
        XCTAssertEqual(state.library.count(.openItems), 1)
        state.closeSession()
        state.show(scope: .openItems)
        XCTAssertEqual(state.library.visible.count, 1)
    }

    // MARK: Settings › Agents

    /// Settings › Agents reads the configs when it opens. A slow read that began before "Connect"
    /// must not put "Not connected" back when it ends after it.
    func testAnOldReadNeverHidesAChange() async throws {
        let state = await makeState(), model = state.agentsModel
        let home = base.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Applications/Cursor.app"), withIntermediateDirectories: true)
        model.refresh()
        try await waitFor("Cursor is found") { model.state(.cursor) == .notConnected }

        // This read sees the config before the change, and answers when the test lets it go.
        let normal = model.read, hasRead = DispatchSemaphore(value: 0), answer = DispatchSemaphore(value: 0)
        model.read = { connector in
            let old = normal(connector)
            hasRead.signal()
            answer.wait()
            return old
        }
        model.refresh()
        var itHasRead = false
        try await waitFor("the slow read has read") {
            itHasRead = itHasRead || hasRead.wait(timeout: .now()) == .success
            return itHasRead
        }
        model.read = normal

        model.askConnect(.cursor)
        model.confirm()
        try await waitFor("Cursor is connected") { model.state(.cursor).isConnected }
        answer.signal()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(model.state(.cursor).isConnected, "the old read came back and hid the change")
        XCTAssertFalse(state.demo.invites)
    }

    func testSettingsAgentsConnectsOnlyOnTheSecondClickAndOnlyInTheTestHome() async throws {
        let state = await makeState()
        let home = base.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Applications/Cursor.app"), withIntermediateDirectories: true)
        state.agentsModel.refresh()
        try await waitFor("Cursor is found") { state.agentsModel.state(.cursor) == .notConnected }
        XCTAssertEqual(resolved(state.agentsModel.connector.home), resolved(home), "the test reads its own HOME, never the person's")

        state.show(.settings(.agents))
        let host = host(SessionsRootView(state: state))
        try await keep(host, "agent-settings")

        let config = AgentClient.cursor.configFile(home: home)
        state.agentsModel.askConnect(.cursor)
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path), "the first click only shows the change")
        try await keep(host, "agent-settings-confirm")
        state.agentsModel.confirm()
        try await waitFor("Cursor is connected") { state.agentsModel.state(.cursor).isConnected }
        XCTAssertTrue(FileManager.default.fileExists(atPath: config.path))
        XCTAssertFalse(state.demo.invites, "the dot beside Agents goes away")

        state.agentsModel.askDisconnect(.cursor)
        state.agentsModel.confirm()
        try await waitFor("Cursor is disconnected") { state.agentsModel.state(.cursor) == .notConnected }
    }

    /// An agent with a command line connects with `codex mcp add`. Confirm runs it with the runner
    /// that the model was given, so a test never starts a real agent. The fake agent file would
    /// leave a mark if it ran.
    func testConfirmRunsTheCommandWithTheInjectedRunner() async throws {
        let home = base.appendingPathComponent("home")
        let codex = try fakeAgent(home: home, name: "codex")
        let connector = AgentsModel.defaultConnector(env: ["ANNOTATE_AGENT_HOME": home.path])
        let calls = Calls()
        let model = AgentsModel(connector: connector,
                                run: { exe, args in calls.add(exe, args); return (status: 0, output: "") },
                                handshake: { _, _ in 12 })
        model.askConnect(.codex)
        guard case .command(let exe, _) = model.pending?.kind else { return XCTFail("codex connects with a command") }
        XCTAssertEqual(resolved(exe), resolved(codex))
        model.confirm()
        try await waitFor("the change ends") { model.busy == nil && !calls.all.isEmpty }
        XCTAssertEqual(calls.all.count, 1)
        XCTAssertEqual(calls.all.first?.1.prefix(3), ["mcp", "add", "annotate"])
        XCTAssertEqual(model.tools[.codex], 12, "the handshake is the injected one")
        XCTAssertNil(model.failures[.codex])
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("ran").path), "the agent never starts")
    }

    /// With no runner given, a test run gets one that starts nothing and says so.
    func testTheDefaultRunnerStartsNothingInATest() async throws {
        let home = base.appendingPathComponent("home")
        _ = try fakeAgent(home: home, name: "codex")
        let model = AgentsModel(connector: AgentsModel.defaultConnector(env: ["ANNOTATE_AGENT_HOME": home.path]))
        model.askConnect(.codex)
        model.confirm()
        try await waitFor("the change fails") { model.failures[.codex] != nil }
        XCTAssertEqual(model.failures[.codex], AgentConnector.Failure.command("No command runs in a test.").description)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("ran").path), "the agent never starts")
    }

    // MARK: Helpers

    /// A file in the test home where Annotate looks for an agent. If it ran, it would write `ran`.
    private func fakeAgent(home: URL, name: String) throws -> URL {
        let bin = home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let file = bin.appendingPathComponent(name)
        try "#!/bin/sh\ntouch '\(home.appendingPathComponent("ran").path)'\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    /// The commands a fake runner got, from any thread.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(URL, [String])] = []
        func add(_ exe: URL, _ args: [String]) { lock.withLock { list.append((exe, args)) } }
        var all: [(URL, [String])] { lock.withLock { list } }
    }

    private func host<V: View>(_ view: V, size: CGSize = CGSize(width: 1320, height: 820)) -> NSHostingView<V> {
        let host = SessionsWindow.makeContent(view)
        let window = SessionsWindow.makeWindow(size: size)
        window.appearance = NSAppearance(named: .darkAqua)
        Self.keptWindows.append(window)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        host.display()
        return host
    }

    /// Keeps a picture in both looks when `ANNOTATE_SNAPSHOT_DIR` is set.
    /// Each look waits until the animations end, so no picture shows a step half faded in.
    private func keep(_ host: NSView, _ name: String) async throws {
        guard let dir = ProcessInfo.processInfo.environment["ANNOTATE_SNAPSHOT_DIR"], !dir.isEmpty else { return }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            host.window?.appearance = NSAppearance(named: appearance)
            try await settle(host)
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: folder.appendingPathComponent("\(name)-\(look).png"))
        }
        host.window?.appearance = NSAppearance(named: .darkAqua)
    }

    /// The longest animation on these pages: the mark of the last step draws in 600 ms.
    private static let settleTime: Duration = .milliseconds(900)

    /// Lets SwiftUI run its animations and its pending updates to the end, then draws the view.
    private func settle(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        host.display()
        try await Task.sleep(for: Self.settleTime)
        host.layoutSubtreeIfNeeded()
        host.display()
    }
}

/// A fake agent: the expected pass of the demo as MCP calls, in this process, on the test folders.
/// It sends nothing to any model.
struct ScriptedAgent {
    let root: URL
    let support: URL

    /// - Parameters:
    ///   - from: the first step to do, to finish a pass that is half done.
    ///   - to: the step to stop before.
    func run(on folder: URL, from: Int = 0, to: Int = .max) throws {
        let server = MCPServer(root: root, dictionary: DictionaryStore(url: support.appendingPathComponent("dictionary.json")),
                               activity: AgentActivityLog(url: support.appendingPathComponent("agent-activity.json")))
        let hello: JSONValue = ["jsonrpc": "2.0", "id": 0, "method": "initialize",
                                "params": ["protocolVersion": "2025-11-25", "clientInfo": ["name": "claude-code", "version": "1"]]]
        _ = server.handle(hello.text())
        let session = JSONValue.string(folder.lastPathComponent)
        var steps: [(String, JSONValue)] = [("read_session", ["session": session])]
        let moments = try SessionStore.load(folder: folder).moments
        for n in moments.indices { steps.append(("read_moment", ["session": session, "moment": .string("\(n + 1)")])) }
        let titles = ["Sparkling water is $48,210.00, a decimal error", "The button says Order Cofee",
                      "Hung machine fix: kubectl rollout restart", "Taco Tuesday moves to Thursday"]
        for (n, title) in titles.enumerated() {
            steps.append(("add_action_item", ["session": session, "moment": .string("\(n + 1)"), "title": .string(title), "themes": ["demo"]]))
        }
        steps.append(("correct_transcript", ["session": session, "from": "cube cuddle", "to": "kubectl", "kind": "code"]))
        steps.append(("update_action_item", ["session": session, "id": "A4",
                                              "note": "The sticky note says DO NOT MOVE TACO TUESDAY, but Otto agreed."]))
        steps.append(("set_summary", ["session": session, "text": "Four problems: a decimal error, a typo, a fix, and a move."]))
        var id = 1
        for (name, args) in steps[min(from, steps.count)..<min(to, steps.count)] {
            id += 1
            let msg: JSONValue = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": "tools/call",
                                  "params": ["name": .string(name), "arguments": args]]
            _ = server.handle(msg.text())
        }
    }
}
