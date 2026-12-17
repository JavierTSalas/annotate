import AnnotateCore
import AnnotateInsights
import Foundation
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
        var models: [InsightsModel] = [], claudes: [URL?] = []
        func add(_ m: InsightsModel, _ c: URL?) { models.append(m); claudes.append(c) }
    }

    private func worker(_ model: InsightsModel, calls: Calls, located: @escaping () -> Void) async -> (InsightsWorker, LibraryModel) {
        let settings = SettingsStore(url: root.appendingPathComponent("settings.json"))
        settings.update { $0.sessionInsightsModel = model }
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil),
                                   defaults: UserDefaults(suiteName: "annotate.tests.\(UUID().uuidString)")!)
        await library.refresh()
        let worker = InsightsWorker(library: library, settings: settings)
        worker.locate = { located(); return URL(fileURLWithPath: "/nonexistent/claude") }
        worker.enrich = { _, _, m, claude in
            await calls.add(m, claude)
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
