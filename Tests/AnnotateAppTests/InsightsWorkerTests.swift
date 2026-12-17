import AnnotateCore
import AnnotateInsights
import AppKit
import XCTest
@testable import AnnotateApp

/// What the background worker may start, with fakes only: no process, no model.
@MainActor
final class InsightsWorkerTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-worker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await SessionsDemo.write(into: root)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// What the worker asked for.
    private actor Calls {
        var models: [InsightsModel] = [], claudes: [URL?] = [], sent: [String] = []
        func add(_ m: InsightsModel, _ c: URL?, _ id: String) { models.append(m); claudes.append(c); if c != nil { sent.append(id) } }
    }

    private func worker(_ model: InsightsModel, calls: Calls, agreed: Bool = true, located: @escaping () -> Void) async -> (InsightsWorker, LibraryModel) {
        let settings = SettingsStore(url: root.appendingPathComponent("settings.json"))
        settings.update {
            $0.sessionInsightsModel = model
            if agreed, let p = model.provider { $0.aiConsent = AIConsent(provider: p, destination: "Anthropic, through Claude Code", scope: .allSessions) }
        }
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil),
                                   defaults: UserDefaults(suiteName: "annotate.tests.\(UUID().uuidString)")!)
        await library.refresh()
        let worker = InsightsWorker(library: library, settings: settings)
        worker.locate = { located(); return URL(fileURLWithPath: "/nonexistent/claude") }
        worker.enrich = { job in
            await calls.add(job.model, job.claude, job.entry.id)
            return .nothingToSay
        }
        return (worker, library)
    }

    private func finish(_ worker: InsightsWorker, _ calls: Calls, atLeast n: Int) async throws {
        for _ in 0..<400 {
            if await calls.models.count >= n, worker.current == nil { return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// "On this Mac" never looks for Claude Code and never passes it on.
    func testOnThisMacNeverTouchesClaudeCode() async throws {
        let calls = Calls()
        var looked = 0
        let (worker, library) = await worker(.device, calls: calls) { looked += 1 }
        worker.kick()
        try await finish(worker, calls, atLeast: 1)
        worker.redo(try XCTUnwrap(library.library.entries.first { $0.hasTranscript }))
        try await Task.sleep(for: .milliseconds(100))
        let models = await calls.models, claudes = await calls.claudes
        XCTAssertFalse(models.isEmpty)
        XCTAssertTrue(models.allSatisfy { !$0.usesClaude }, "\(models)")
        XCTAssertTrue(claudes.allSatisfy { $0 == nil })
        XCTAssertEqual(looked, 0, "the worker looked for Claude Code")
    }

    func testOffNeverTouchesClaudeCode() async throws {
        let calls = Calls()
        var looked = 0
        let (worker, _) = await worker(.off, calls: calls) { looked += 1 }
        worker.kick()
        try await finish(worker, calls, atLeast: 1)
        let models = await calls.models, claudes = await calls.claudes
        XCTAssertTrue(models.allSatisfy { $0 == .off })
        XCTAssertTrue(claudes.allSatisfy { $0 == nil })
        XCTAssertEqual(looked, 0)
        XCTAssertEqual(worker.statusText, "Automatic names are off")
    }

    /// Only a person who picked Claude gets Claude.
    func testClaudeRunsOnlyWhenItIsPicked() async throws {
        let calls = Calls()
        var looked = 0
        let (worker, _) = await worker(.haiku, calls: calls) { looked += 1 }
        worker.kick()
        try await finish(worker, calls, atLeast: 1)
        let claudes = await calls.claudes
        XCTAssertGreaterThan(looked, 0)
        XCTAssertTrue(claudes.contains { $0 != nil })
    }

    /// A second guard in the runner: it starts no process for a setting that stays on this Mac.
    func testTheRunnerRefusesASettingThatStaysOnThisMac() async throws {
        let marker = root.appendingPathComponent("started")
        let script = root.appendingPathComponent("claude")
        try Data("#!/bin/sh\ntouch '\(marker.path)'\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        do {
            _ = try await ClaudeCodeRunner(executable: script, model: .device).run(prompt: "hello")
            XCTFail("the runner started")
        } catch let e as ClaudeCodeRunner.Failure {
            XCTAssertEqual(e, .notForClaude)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    /// "On this Mac" stops a Claude run that is under way: the process ends, and no answer comes back.
    func testACancelledRunStopsTheProcess() async throws {
        let pidFile = root.appendingPathComponent("pid")
        let script = root.appendingPathComponent("claude")
        try Data("#!/bin/sh\necho $$ > '\(pidFile.path)'\nexec sleep 30\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        setenv("ANNOTATE_SUPPORT_DIR", root.appendingPathComponent("support").path, 1)
        defer { unsetenv("ANNOTATE_SUPPORT_DIR") }
        let run = Task { try await ClaudeCodeRunner(executable: script, model: .haiku).run(prompt: "hello") }
        var pid: pid_t = 0
        for _ in 0..<400 where pid == 0 {
            try await Task.sleep(for: .milliseconds(10))
            pid = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        }
        XCTAssertGreaterThan(pid, 0)
        run.cancel()
        let start = ContinuousClock.now
        do { _ = try await run.value; XCTFail("a cancelled run gave an answer") } catch {}
        for _ in 0..<200 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotEqual(kill(pid, 0), 0, "the process still runs")
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        let left = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("support/agent-context").path)
        XCTAssertEqual(left, [], "the prompt stayed on disk")
    }

    /// The worker drops the old writer's work, and the new writer gets the same session again.
    func testANewWriterTakesOverAtOnce() async throws {
        let calls = Calls()
        let (worker, _) = await worker(.haiku, calls: calls) {}
        worker.enrich = { job in
            await calls.add(job.model, job.claude, job.entry.id)
            if job.model.usesClaude { try await Task.sleep(for: .seconds(20)); XCTFail("the old run went on") }
            return .nothingToSay
        }
        worker.kick()
        for _ in 0..<400 where await calls.models.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let start = ContinuousClock.now
        worker.setModel(.device)
        try await finish(worker, calls, atLeast: 3)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        let models = await calls.models
        XCTAssertEqual(models.filter(\.usesClaude).count, 1)
        XCTAssertFalse(models.dropFirst().isEmpty)
        XCTAssertTrue(models.dropFirst().allSatisfy { !$0.usesClaude })
    }

    /// Picking Claude asks first. Until the named button, the setting stays and nothing runs.
    func testClaudeAsksFirst() async throws {
        let window = SessionsWindow(root: root, syncQueueURL: nil, live: false)
        defer { window.close() }
        let state = window.state
        state.insights.locate = { XCTFail("looked for Claude Code before the answer"); return nil }
        let before = state.insights.model
        XCTAssertFalse(before.usesClaude)
        state.chooseWriter(.sonnet)
        XCTAssertEqual(state.consent?.model, .sonnet)
        XCTAssertEqual(state.insights.model, before)
        state.consent = nil
        XCTAssertEqual(state.insights.model, before)
        XCTAssertNil(state.settings.settings.aiConsent)

        state.insights.locate = { nil }
        state.chooseWriter(.sonnet)
        state.agree(try XCTUnwrap(state.consent), scope: .newSessions)
        XCTAssertNil(state.consent)
        XCTAssertEqual(state.insights.model, .sonnet)
        let yes = try XCTUnwrap(state.settings.settings.aiConsent)
        XCTAssertEqual(yes.provider, "claude_code")
        XCTAssertEqual(yes.destination, "Anthropic, through Claude Code")
        XCTAssertEqual(yes.scope, .newSessions)
        // The other Claude model has the same provider. Back to this Mac takes the yes back.
        state.chooseWriter(.haiku)
        XCTAssertNil(state.consent)
        state.chooseWriter(.device)
        XCTAssertNil(state.settings.settings.aiConsent)
        state.chooseWriter(.haiku)
        XCTAssertNotNil(state.consent, "a new change to Claude needs a new yes")
        XCTAssertEqual(state.insights.model, .device)
    }

    /// A setting alone, for example from the command line, sends nothing.
    func testASettingWithoutAYesSendsNothing() async throws {
        let calls = Calls()
        var looked = 0
        let (worker, _) = await worker(.sonnet, calls: calls, agreed: false) { looked += 1 }
        worker.kick()
        try await finish(worker, calls, atLeast: 4)
        let sent = await calls.sent, models = await calls.models
        XCTAssertEqual(sent, [])
        XCTAssertTrue(models.allSatisfy { !$0.usesClaude })
        XCTAssertEqual(looked, 0)
        XCTAssertEqual(worker.statusText, "Names wait for your yes to Claude")
    }

    /// "New sessions only" leaves the older ones alone, and "All" still skips a marked one.
    func testTheYesCoversOnlyWhatItSays() async throws {
        let calls = Calls()
        let (worker, library) = await worker(.device, calls: calls) {}
        worker.kick()
        try await finish(worker, calls, atLeast: 4)
        func yes(_ scope: AIConsent.Scope) -> AIConsent { AIConsent(provider: "claude_code", destination: "Anthropic, through Claude Code", scope: scope) }
        worker.setModel(.sonnet, consent: yes(.newSessions))
        try await finish(worker, calls, atLeast: 8)
        var sent = await calls.sent
        XCTAssertEqual(sent, [], "an older session went out")
        let old = try XCTUnwrap(library.library.entries.first { $0.hasTranscript })
        XCTAssertTrue(worker.mustAsk(old))

        try worker.keepFromAI(true, old)
        await library.refresh()
        worker.setModel(.sonnet, consent: yes(.allSessions))
        try await finish(worker, calls, atLeast: 16)
        sent = await calls.sent
        XCTAssertFalse(sent.isEmpty)
        XCTAssertFalse(sent.contains(old.id), "a marked session went out")
        let marked = try XCTUnwrap(library.library.entries.first { $0.id == old.id })
        XCTAssertEqual(marked.keptFromAI, true)
        worker.redo(marked)
        try await Task.sleep(for: .milliseconds(80))
        sent = await calls.sent
        XCTAssertFalse(sent.contains(old.id))
    }

    /// The mark stops the run that is under way.
    func testTheMarkStopsARun() async throws {
        let calls = Calls()
        let (worker, library) = await worker(.sonnet, calls: calls) {}
        worker.enrich = { job in
            await calls.add(job.model, job.claude, job.entry.id)
            if job.claude != nil { try await Task.sleep(for: .seconds(20)); XCTFail("the run went on") }
            return .nothingToSay
        }
        worker.kick()
        for _ in 0..<400 where await calls.sent.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let first = await calls.sent.first
        let id = try XCTUnwrap(first)
        let entry = try XCTUnwrap(library.library.entries.first { $0.id == id })
        try worker.keepFromAI(true, entry)
        XCTAssertTrue(SessionPrivacy.isMarked(folder: entry.folder))
        worker.setModel(.off)
        let sent = await calls.sent
        XCTAssertLessThanOrEqual(sent.filter { $0 == id }.count, 2)
    }

    func testTestsNeverTouchTheClipboardOfThePerson() {
        let count = NSPasteboard.general.changeCount
        copyToClipboard("from a test")
        XCTAssertEqual(Clipboard.board.string(forType: .string), "from a test")
        XCTAssertEqual(NSPasteboard.general.changeCount, count)
    }

    /// The path in the app: the window's own worker stays quiet in tests.
    func testTheTestWindowRunsNothingInTheBackground() async {
        let window = SessionsWindow(root: root, syncQueueURL: nil, live: false)
        XCTAssertFalse(window.state.insights.enabled)
        window.close()
    }

    /// Tests change settings. None of them may reach the settings of the person at this Mac.
    func testTestsNeverOpenTheRealSettings() {
        XCTAssertNotEqual(SettingsStore.shared.url.standardizedFileURL, AnnotateSettings.defaultURL.standardizedFileURL)
        let old = ProcessInfo.processInfo.environment["ANNOTATE_SETTINGS_FILE"]
        unsetenv("ANNOTATE_SETTINGS_FILE")
        defer { if let old { setenv("ANNOTATE_SETTINGS_FILE", old, 1) } }
        XCTAssertNotEqual(SettingsStore.defaultURL.standardizedFileURL, AnnotateSettings.defaultURL.standardizedFileURL)
    }
}
