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

    /// A provider that leaves the Mac and is never called: the worker's `enrich` is a fake.
    private struct Remote: AIProvider {
        var id = "codex"
        var label = "Codex"
        var privacyLine = "Text goes to a test."
        var leavesDevice = true
        var destination = "OpenAI, through Codex"
        func availability() async -> AIAvailability { .ready }
        func complete(_ request: AIRequest) async throws -> AIResponse { XCTFail("a real call"); throw AIFailure.noAnswer }
    }

    /// What the worker asked for.
    private actor Calls {
        var models: [InsightsModel] = [], providers: [String?] = [], sent: [String] = []
        func add(_ m: InsightsModel, _ p: (any AIProvider)?, _ id: String) {
            models.append(m)
            providers.append(p?.id)
            if p != nil { sent.append(id) }
        }
    }

    private func yes(_ scope: AIConsent.Scope = .allSessions) -> AIConsent {
        AIConsent(provider: "codex", destination: "OpenAI, through Codex", scope: scope)
    }

    private func worker(_ model: InsightsModel, calls: Calls, agreed: Bool = true, made: @escaping () -> Void) async -> (InsightsWorker, LibraryModel) {
        let settings = SettingsStore(url: root.appendingPathComponent("settings.json"))
        settings.update {
            $0.setAIProvider(.codex)
            $0.sessionInsightsModel = model
            if agreed, model == .provider { $0.aiConsent = yes() }
        }
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil),
                                   defaults: UserDefaults(suiteName: "annotate.tests.\(UUID().uuidString)")!)
        await library.refresh()
        let worker = InsightsWorker(library: library, settings: settings)
        worker.makeProvider = { _ in made(); return Remote() }
        worker.enrich = { job in
            await calls.add(job.model, job.provider, job.entry.id)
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

    /// "On this Mac" never makes a provider and never passes one on.
    func testOnThisMacNeverTouchesAProvider() async throws {
        let calls = Calls()
        var made = 0
        let (worker, library) = await worker(.device, calls: calls) { made += 1 }
        worker.kick()
        try await finish(worker, calls, atLeast: 1)
        worker.redo(try XCTUnwrap(library.library.entries.first { $0.hasTranscript }))
        try await Task.sleep(for: .milliseconds(100))
        let models = await calls.models, providers = await calls.providers
        XCTAssertFalse(models.isEmpty)
        XCTAssertTrue(models.allSatisfy { $0 != .provider }, "\(models)")
        XCTAssertTrue(providers.allSatisfy { $0 == nil })
        XCTAssertEqual(made, 0, "the worker made a provider")
        XCTAssertTrue(worker.statusText.hasPrefix("Smart search · On this Mac") || OnDeviceInsights.problem != nil, worker.statusText)
    }

    func testOffNeverTouchesAProvider() async throws {
        let calls = Calls()
        var made = 0
        let (worker, _) = await worker(.off, calls: calls) { made += 1 }
        worker.kick()
        try await finish(worker, calls, atLeast: 1)
        let models = await calls.models, providers = await calls.providers
        XCTAssertTrue(models.allSatisfy { $0 == .off })
        XCTAssertTrue(providers.allSatisfy { $0 == nil })
        XCTAssertEqual(made, 0)
        XCTAssertEqual(worker.statusText, "Smart search · Off · Turn it on in Settings")
    }

    /// Only a person who picked a provider, and said yes, gets it.
    func testTheProviderRunsOnlyWhenItIsPicked() async throws {
        let calls = Calls()
        var made = 0
        let (worker, _) = await worker(.provider, calls: calls) { made += 1 }
        worker.kick()
        try await finish(worker, calls, atLeast: 1)
        let providers = await calls.providers
        XCTAssertGreaterThan(made, 0)
        XCTAssertTrue(providers.contains("codex"))
    }

    /// The bug of today: back to "On this Mac" from any screen stops the run under way at once.
    /// Here the change comes as a plain settings write, as from the Settings page or the command line.
    func testSwitchingBackFromAnyScreenStopsTheRunAtOnce() async throws {
        let calls = Calls()
        let (worker, _) = await worker(.provider, calls: calls) {}
        worker.enrich = { job in
            await calls.add(job.model, job.provider, job.entry.id)
            if job.provider != nil { try await Task.sleep(for: .seconds(20)); XCTFail("the old run went on") }
            return .nothingToSay
        }
        worker.kick()
        for _ in 0..<400 where await calls.sent.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let start = ContinuousClock.now
        worker.setModel(.device)
        try await finish(worker, calls, atLeast: 3)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        let models = await calls.models
        XCTAssertEqual(models.filter { $0 == .provider }.count, 1)
        XCTAssertTrue(models.dropFirst().allSatisfy { $0 != .provider })
    }

    /// A change of the settings file alone (another screen, the command line) restarts the worker too.
    func testAChangeOfTheSettingsFromElsewhereStopsTheRun() async throws {
        let calls = Calls()
        let (worker, _) = await worker(.provider, calls: calls) {}
        worker.enrich = { job in
            await calls.add(job.model, job.provider, job.entry.id)
            if job.provider != nil { try await Task.sleep(for: .seconds(20)); XCTFail("the old run went on") }
            return .nothingToSay
        }
        worker.kick()
        for _ in 0..<400 where await calls.sent.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        var old = AnnotateSettings()
        old.sessionInsightsModel = .provider
        var new = old
        new.sessionInsightsModel = .device
        let start = ContinuousClock.now
        worker.settingsChanged(old, new)
        XCTAssertNil(worker.current)
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(200))
    }

    /// Picking a provider that leaves the Mac asks first. Until the named button, the setting stays and nothing runs.
    func testAProviderAsksFirst() async throws {
        let window = SessionsWindow(root: root, syncQueueURL: nil, live: false)
        defer { window.close() }
        let state = window.state
        state.settings.update { $0.setAIProvider(.codex) }
        state.insights.makeProvider = { _ in XCTFail("made a provider before the answer"); return nil }
        let before = state.insights.model
        XCTAssertEqual(before, .device)
        state.chooseWriter(.provider)
        XCTAssertEqual(state.consent?.provider, .codex)
        XCTAssertEqual(state.consent?.destination, "OpenAI, through Codex")
        XCTAssertEqual(state.insights.model, before)
        state.consent = nil
        XCTAssertEqual(state.insights.model, before)
        XCTAssertNil(state.settings.settings.aiConsent)

        state.insights.makeProvider = { _ in Remote() }
        state.chooseWriter(.provider)
        state.agree(try XCTUnwrap(state.consent), scope: .newSessions)
        XCTAssertNil(state.consent)
        XCTAssertEqual(state.insights.model, .provider)
        let given = try XCTUnwrap(state.settings.settings.aiConsent)
        XCTAssertEqual(given.provider, "codex")
        XCTAssertEqual(given.destination, "OpenAI, through Codex")
        XCTAssertEqual(given.scope, .newSessions)
        // Back to this Mac takes the yes back. A new change needs a new yes.
        state.chooseWriter(.device)
        XCTAssertNil(state.settings.settings.aiConsent)
        state.chooseWriter(.provider)
        XCTAssertNotNil(state.consent, "a new change to the provider needs a new yes")
        XCTAssertEqual(state.insights.model, .device)
    }

    /// No provider picked yet: the choice opens the settings page and changes nothing.
    func testNoProviderOpensItsSettings() async throws {
        let window = SessionsWindow(root: root, syncQueueURL: nil, live: false)
        defer { window.close() }
        let state = window.state
        state.settings.update { $0.setAIProvider(nil) }
        state.chooseWriter(.provider)
        XCTAssertNil(state.consent)
        XCTAssertEqual(state.page, .settings(.ai))
        XCTAssertEqual(state.insights.model, .device)
    }

    /// A setting alone, for example from the command line, sends nothing.
    func testASettingWithoutAYesSendsNothing() async throws {
        let calls = Calls()
        let (worker, _) = await worker(.provider, calls: calls, agreed: false) {}
        worker.kick()
        try await finish(worker, calls, atLeast: 4)
        let sent = await calls.sent, models = await calls.models
        XCTAssertEqual(sent, [])
        XCTAssertTrue(models.allSatisfy { $0 != .provider })
        XCTAssertEqual(worker.statusText, "Smart search waits for your yes to Codex")
        XCTAssertTrue(worker.waitsForYes)
        XCTAssertEqual(worker.consentRequest()?.provider, .codex)
    }

    /// "New sessions only" leaves the older ones alone, and "All" still skips a marked one.
    func testTheYesCoversOnlyWhatItSays() async throws {
        let calls = Calls()
        let (worker, library) = await worker(.device, calls: calls) {}
        worker.kick()
        try await finish(worker, calls, atLeast: 4)
        worker.setModel(.provider, consent: yes(.newSessions))
        try await finish(worker, calls, atLeast: 8)
        var sent = await calls.sent
        XCTAssertEqual(sent, [], "an older session went out")
        let old = try XCTUnwrap(library.library.entries.first { $0.hasTranscript })
        XCTAssertTrue(worker.mustAsk(old))

        try worker.keepFromAI(true, old)
        await library.refresh()
        worker.setModel(.provider, consent: yes(.allSessions))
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
        let (worker, library) = await worker(.provider, calls: calls) {}
        worker.enrich = { job in
            await calls.add(job.model, job.provider, job.entry.id)
            if job.provider != nil { try await Task.sleep(for: .seconds(20)); XCTFail("the run went on") }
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

    /// Keys of providers never reach the Keychain in a test.
    func testKeysStayInMemoryInTests() throws {
        XCTAssertTrue(AIKeyStore.store is MemoryAIKeyStore)
        XCTAssertNil(AIKeyStore.read(.openRouter))
        XCTAssertThrowsError(try AIKeyStore.save("sk-test", for: .openRouter))
        let memory = MemoryAIKeyStore()
        try memory.save("sk-test", for: .openRouter)
        XCTAssertEqual(AIKeyStore.reader(for: .openRouter, in: memory)(), "sk-test")
        XCTAssertNil(AIKeyStore.reader(for: .codex, in: memory)(), "an agent takes no key")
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
