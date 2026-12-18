import AnnotateCore
import AppKit
import AVKit
import SwiftUI
import XCTest
@testable import AnnotateApp

/// The pictures of the README and the guide, drawn by the views of the app from demo data
/// only: no real session, no real settings, no real agent config. Runs only when
/// `ANNOTATE_README_IMAGES` names the folder for the pictures:
///
///     ANNOTATE_README_IMAGES=docs/guide/images swift test --filter ReadmePictureTests
@MainActor
final class ReadmePictureTests: XCTestCase {
    private var out: URL!
    private var base: URL!
    private var root: URL!
    private var home: URL!
    private var settings: SettingsStore!
    private var defaults: UserDefaults!
    /// The window of a picture in points. The pictures have twice as many pixels.
    private let size = CGSize(width: 1040, height: 680)
    /// The path that the agents get in a real install. It is only shown: a test run starts no tool.
    private static let tool = "/Applications/Annotate.app/Contents/Helpers/annotate"
    private static let variables = ["ANNOTATE_SETTINGS_FILE", "ANNOTATE_SUPPORT_DIR", "ANNOTATE_SESSIONS_ROOT", "ANNOTATE_AGENT_HOME",
                                    "ANNOTATE_AGENT_TOOL"]
    private var saved: [(String, String?)] = []

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["ANNOTATE_README_IMAGES"], !path.isEmpty else {
            throw XCTSkip("Set ANNOTATE_README_IMAGES to draw the pictures of the README.")
        }
        out = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        // Every file of the app goes to a folder of this test: sessions, settings, the support
        // folder and the agent configs.
        base = tempFolder()
        root = base.appendingPathComponent("sessions")
        home = base.appendingPathComponent("home")
        let support = base.appendingPathComponent("support")
        for folder in [root!, home!, support] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        saved = Self.variables.map { ($0, ProcessInfo.processInfo.environment[$0]) }
        setenv("ANNOTATE_SETTINGS_FILE", base.appendingPathComponent("settings.json").path, 1)
        setenv("ANNOTATE_SUPPORT_DIR", support.path, 1)
        setenv("ANNOTATE_SESSIONS_ROOT", root.path, 1)
        setenv("ANNOTATE_AGENT_HOME", home.path, 1)
        setenv("ANNOTATE_AGENT_TOOL", Self.tool, 1)
        settings = SettingsStore(url: base.appendingPathComponent("settings.json"))
        PosterStore.shared = PosterStore(folder: tempFolder())
        defaults = UserDefaults(suiteName: "annotate.tests.\(UUID().uuidString)")
        try await SessionsDemo.write(into: root)
    }

    override func tearDown() async throws {
        for (name, value) in saved {
            if let value { setenv(name, value, 1) } else { unsetenv(name) }
        }
        if let base { try? FileManager.default.removeItem(at: base) }
    }

    private func makeState() async -> SessionsState {
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil), defaults: defaults)
        let state = SessionsState(library: library, settings: settings, calendarAccess: nil, storageBackend: FakeStorage(),
                                  background: false, dictionaryStore: nil)
        await state.library.refresh()
        for hit in state.library.visible.prefix(12) { _ = await PosterStore.shared.image(hit.entry) }
        return state
    }

    /// The session page with the Summary panel: one follow-up that an agent settled with the
    /// commit of its fix, and one that is open.
    func testAgentFollowUp() async throws {
        var state = await makeState()
        let call = try XCTUnwrap(state.library.visible.first { $0.entry.displayTitle == "Q4 forecast review" }?.entry)
        try SessionInsights(
            model: "device", generatedAt: .now(), source: "demo",
            summary: "Hosting costs doubled since October. The team moves the batch jobs to cheaper machines and wants the forecast per region.",
            topics: ["Hosting costs", "Forecast"], tags: ["budget", "q4"],
            actionItems: ["Fix the legend that covers the totals of the chart", "Send the cost per region to Dana"]).save(folder: call.folder)
        // What an agent does through `update_action_item` with `id` F1, a status and a link.
        // It did so a while ago: the header shows no agent at work.
        let then = UTCStamp(date: Date().addingTimeInterval(-1800))
        let session = try AgentSession(folder: call.folder)
        let item = try WorkStore.adopt(followUp: "F1", by: "claude-code", in: session, now: then)
        var change = WorkStore.ItemChange()
        change.status = .done
        change.note = "The legend sits under the chart now."
        change.by = "claude-code"
        _ = try WorkStore.change(item.id, change, fix: "https://github.com/JavierTSalas/annotate/commit/958e838", in: session, now: then)

        state = await makeState()
        await state.open(id: call.id)
        let review = try XCTUnwrap(state.review)
        review.tab = .summary
        try draw(SessionsRootView(state: state), "agent-followup")
    }

    /// Settings › Agents: the agents on this Mac, one connected, and the change that the first
    /// click on Connect shows before the second click makes it.
    func testAgentConnect() async throws {
        // The agents of a made-up home: two command lines that never run, and three apps.
        let bin = home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in ["claude", "codex"] {
            let file = bin.appendingPathComponent(name)
            try "#!/bin/sh\nexit 1\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        for app in ["Claude.app", "Cursor.app", "Visual Studio Code.app"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent("Applications/\(app)"), withIntermediateDirectories: true)
        }
        let state = await makeState()
        let agents = state.agentsModel
        XCTAssertEqual(agents.connector.home.resolvingSymlinksInPath().path, home.resolvingSymlinksInPath().path, "the made-up home, never the real one")
        // Cursor is connected: its entry is in the config of the made-up home.
        try agents.connector.apply(agents.connector.connectChange(.cursor))
        agents.refresh()
        try await waitFor("the agents are read") { agents.state(.cursor).isConnected && agents.state(.claudeCode) == .notConnected }
        XCTAssertEqual(AgentClient.allCases.filter { agents.state($0) == .notInstalled }, [])

        state.show(.settings(.agents))
        agents.askConnect(.claudeCode)
        XCTAssertEqual(agents.pending?.detail, "claude mcp add --scope user annotate -- \(Self.tool) mcp")
        try draw(SessionsRootView(state: state), "agent-connect", size: CGSize(width: 1040, height: 780))
    }

    /// The main window: the library with the demo sessions and the made-up meeting of the agent demo.
    func testSessions() async throws {
        let state = await makeState()
        // No film is made for the demo: its page shows the screenshots, as before the film is ready.
        state.demo.renderVideo = { _ in }
        state.demo.trash = { try FileManager.default.removeItem(at: $0) }
        await DemoCenter.warmScreens()
        state.startDemo()
        try await waitFor("the demo opens") { state.review?.entry.isDemo == true }
        state.closeSession()
        await state.library.refresh()
        for hit in state.library.visible.prefix(12) { _ = await PosterStore.shared.image(hit.entry) }
        state.show(.library)
        try draw(SessionsRootView(state: state), "sessions")
    }

    private func waitFor(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), what)
    }

    // MARK: Drawing

    /// Draws a view in the window of the app, in both looks.
    private func draw<V: View>(_ view: V, _ name: String, size: CGSize? = nil) throws {
        let size = size ?? self.size
        for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let host = SessionsWindowTests.host(view, size: size, appearance: appearance)
            // A player draws its film on the graphics card, which a picture of a view does not
            // see. Without it the page shows the first picture of the recording, as it does
            // before the film starts.
            for player in Self.views(of: AVPlayerView.self, in: host) { player.isHidden = true }
            host.display()
            let png = try SessionsWindowTests.png(host)
            XCTAssertLessThan(try SessionsWindowTests.holes(png), 0.02, "\(name)-\(look)")
            try png.write(to: out.appendingPathComponent("\(name)-\(look).png"))
        }
    }

    private static func views<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { views(of: type, in: $0) }
    }
}
