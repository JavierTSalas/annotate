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
        try keep(host, "agent-empty-library")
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
        XCTAssertTrue(state.demo.showGuide)
        XCTAssertTrue(state.demo.exists)
        try keep(host, "agent-guide-look")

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
        let review = try XCTUnwrap(state.review)
        let folder = review.entry.folder

        // Step 1: a click on a moment.
        review.show(review.review.markers[0])
        XCTAssertTrue(state.demo.momentClicked)
        var guide = state.demo.guide(state.agentsModel)
        XCTAssertTrue(guide.isDone(.look))
        XCTAssertEqual(state.demo.shownStep(guide), .connect)
        try keep(host, "agent-guide-connect")

        // Step 3: Copy goes to the pasteboard of the test, never the general one.
        state.demo.viewing = .ask
        try keep(host, "agent-guide-ask")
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
        try keep(host, "agent-work-mid-pass")

        try ScriptedAgent(root: root, support: support).run(on: folder, from: 7)
        await state.demo.poll()
        await review.work.check()
        guide = state.demo.guide(state.agentsModel)
        XCTAssertTrue(guide.isComplete, "checks: \(guide.checksLine)")
        XCTAssertNotNil(guide.finish)
        XCTAssertTrue(state.demo.celebrating)
        XCTAssertEqual(review.work.work?.items.count, 4)
        XCTAssertEqual(review.work.sections.count, 4, "one group for each screen")
        try keep(host, "agent-guide-done")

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

    func testSettingsAgentsConnectsOnlyOnTheSecondClickAndOnlyInTheTestHome() async throws {
        let state = await makeState()
        let home = base.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Applications/Cursor.app"), withIntermediateDirectories: true)
        state.agentsModel.refresh()
        try await waitFor("Cursor is found") { state.agentsModel.state(.cursor) == .notConnected }
        XCTAssertEqual(resolved(state.agentsModel.connector.home), resolved(home), "the test reads its own HOME, never the person's")

        state.show(.settings(.agents))
        let host = host(SessionsRootView(state: state))
        try keep(host, "agent-settings")

        let config = AgentClient.cursor.configFile(home: home)
        state.agentsModel.askConnect(.cursor)
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path), "the first click only shows the change")
        try keep(host, "agent-settings-confirm")
        state.agentsModel.confirm()
        try await waitFor("Cursor is connected") { state.agentsModel.state(.cursor).isConnected }
        XCTAssertTrue(FileManager.default.fileExists(atPath: config.path))
        XCTAssertFalse(state.demo.invites, "the dot beside Agents goes away")

        state.agentsModel.askDisconnect(.cursor)
        state.agentsModel.confirm()
        try await waitFor("Cursor is disconnected") { state.agentsModel.state(.cursor) == .notConnected }
    }

    // MARK: Helpers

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
    private func keep(_ host: NSView, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["ANNOTATE_SNAPSHOT_DIR"], !dir.isEmpty else { return }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            host.window?.appearance = NSAppearance(named: appearance)
            host.layoutSubtreeIfNeeded()
            host.display()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: folder.appendingPathComponent("\(name)-\(look).png"))
        }
        host.window?.appearance = NSAppearance(named: .darkAqua)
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
