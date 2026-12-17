import AnnotateCore
import AnnotateInsights
import Foundation
import Observation

/// Smart search in the background: reads the text on screen, and writes names, summaries,
/// topics and keywords for the sessions that need it, one at a time, with the writer of the
/// settings: the model of this Mac, or the AI provider that the person picked.
///
/// It watches the settings, from any screen and from the command line. A change of the
/// writer, the provider, its model, its endpoint or the yes stops the run under way at once
/// (the task is cancelled, and a local agent is stopped), and the next call reads the yes as
/// it is now.
@MainActor
@Observable
final class InsightsWorker {
    enum Status: Equatable {
        case off
        case idle
        case blocked(String)
        case running(title: String, left: Int)
        case failed(String)
    }

    private(set) var status: Status = .off
    /// The session in work, for a quiet mark on its row.
    private(set) var current: String?
    @ObservationIgnored private let library: LibraryModel
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var redoing: Task<Void, Never>?
    /// Sessions that this run of the app is done with: too little to say, or a failure.
    /// The value is the state of their words, so a new transcript gets a new try.
    @ObservationIgnored private var done: [String: String] = [:]
    /// Makes the provider of the settings. Only the `provider` writer asks for it. Tests put a fake here.
    @ObservationIgnored var makeProvider: (AnnotateSettings) -> (any AIProvider)? = { s in
        s.makeAIProvider(key: AIKeyStore.reader(for: s.aiProvider))
    }
    /// The yes as it is now. A job reads it before each call.
    @ObservationIgnored private let yes = ConsentBox()
    /// The work on one session.
    struct Job: Sendable {
        var entry: LibraryEntry
        var library: SessionLibrary
        var model: InsightsModel
        /// Nil for the model of this Mac, and for off.
        var provider: (any AIProvider)?
        var aiModel: String?
        var consent: AIConsentGate
        /// False once the setting changed. The answer of an old setting is never saved.
        var isCurrent: @Sendable () async -> Bool
    }
    /// The tests put a fake here.
    @ObservationIgnored var enrich: @Sendable (Job) async throws -> SessionEnricher.Outcome = {
        try await SessionEnricher.enrich($0.entry, library: $0.library, model: $0.model, provider: $0.provider, aiModel: $0.aiModel,
                                         consent: $0.consent, isCurrent: $0.isCurrent)
    }
    /// Goes up with each change of the writer or of a mark.
    @ObservationIgnored private var generation = 0
    /// Off in the tests: nothing runs in the background.
    @ObservationIgnored var enabled = true

    init(library: LibraryModel, settings: SettingsStore = .shared) {
        self.library = library
        self.settings = settings
        status = settings.settings.sessionInsightsModel == .off ? .off : .idle
        yes.set(settings.settings.aiConsent)
        settings.observe { [weak self] old, new in
            MainActor.assumeIsolated { self?.settingsChanged(old, new) }
        }
    }

    var model: InsightsModel { settings.settings.sessionInsightsModel }

    /// The name of the writer, for the footer: "On this Mac" or the provider.
    var writerName: String {
        switch model {
        case .off: return "Off"
        case .device: return "On this Mac"
        case .provider: return settings.settings.aiProvider?.label ?? "No provider"
        }
    }

    /// Changes the writer, through the one gate of the settings. A writer that sends text off this
    /// Mac changes only with a yes that covers it; else nothing changes and the answer says to ask.
    /// The change stops the work of the old writer at once (see `settingsChanged`).
    @discardableResult
    func setModel(_ m: InsightsModel, consent: AIConsent? = nil) -> SmartSearchChange {
        var result = SmartSearchChange.applied
        settings.update { result = $0.chooseSmartSearch(m, consent: consent) }
        return result
    }

    /// A change of the settings from any place. Only what the writer depends on restarts it.
    func settingsChanged(_ old: AnnotateSettings, _ new: AnnotateSettings) {
        yes.set(new.aiConsent)
        guard Self.writerSignature(old) != Self.writerSignature(new) else { return }
        done = [:]
        restart()
    }

    static func writerSignature(_ s: AnnotateSettings) -> [String] {
        [s.sessionInsightsModel.rawValue, s.aiProvider?.rawValue ?? "", s.aiModel ?? "", s.aiEndpoint ?? "",
         s.aiConsent.map { "\($0.provider)|\($0.destination)|\($0.scope.rawValue)|\($0.at)" } ?? ""]
    }

    /// Marks a session so that no AI service gets its text, or takes the mark away.
    func keepFromAI(_ on: Bool, _ entry: LibraryEntry) throws {
        try SessionPrivacy.set(on, folder: entry.folder)
        done[entry.id] = nil
        // It may be the one in work.
        restart()
    }

    /// The question to ask when the writer is set but has no yes yet, for example after a change
    /// on the command line or of the provider. Nil when nothing waits.
    func consentRequest(only entry: LibraryEntry? = nil) -> ConsentRequest? {
        let s = settings.settings
        guard s.sessionInsightsModel == .provider, let id = s.aiProvider, let p = s.makeAIProvider(), p.leavesDevice else { return nil }
        return ConsentRequest(provider: id, destination: p.destination, privacyLine: p.privacyLine, only: entry)
    }

    /// True when the writer waits for the yes of the person.
    var waitsForYes: Bool { settings.settings.smartSearchWaitsForYes }

    private func restart() {
        generation += 1
        task?.cancel()
        task = nil
        redoing?.cancel()
        redoing = nil
        current = nil
        status = model == .off ? .off : .idle
        kick()
    }

    /// True while nothing changed since `generation`.
    private func isCurrent(_ g: Int, _ m: InsightsModel) -> Bool { generation == g && model == m }

    /// The provider of the settings, for the `provider` writer only. Nil for any other writer:
    /// "On this Mac" never sees a provider.
    private func provider(for m: InsightsModel) -> (any AIProvider)? { m == .provider ? makeProvider(settings.settings) : nil }

    /// The yes of the person covers the text of this session. Always true for a writer that stays on this Mac.
    private func maySend(_ e: LibraryEntry, _ p: (any AIProvider)?) -> Bool {
        guard let p, p.leavesDevice else { return true }
        guard e.keptFromAI != true, let yes = settings.settings.aiConsent else { return false }
        return yes.covers(p) && yes.covers(sessionStartedAt: e.startedAt)
    }

    /// Why the chosen writer cannot run now. Nil when it can.
    private func problem(_ m: InsightsModel, _ p: (any AIProvider)?) -> String? {
        switch m {
        case .off: return nil
        case .device: return OnDeviceInsights.problem
        case .provider:
            guard let p else { return "Smart search needs a provider. Pick one in Settings." }
            if p.leavesDevice, settings.settings.aiConsent?.covers(p) != true { return "Smart search waits for your yes to \(p.label)" }
            return nil
        }
    }

    private static func state(_ e: LibraryEntry) -> String { "\(e.hasTranscript)|\(e.moments)|\(e.endedAt?.description ?? "")" }

    /// A session is ready when it ended and its transcript had time to land.
    static func isReady(_ e: LibraryEntry, live: URL?, now: Date = Date()) -> Bool {
        if let live, live.lastPathComponent == e.folder.lastPathComponent { return false }
        guard let end = e.endedAt else { return now.timeIntervalSince(e.startedAt.date) > 6 * 3600 }
        return e.hasTranscript || !e.hasRecording || now.timeIntervalSince(end.date) > 10 * 60
    }

    private func wantsName(_ e: LibraryEntry, _ m: InsightsModel) -> Bool {
        m != .off && (e.needsInsights || !(e.insights.map { m.accepts(maker: $0.model) } ?? true))
    }

    /// Starts work when a session needs it. Waits while a recording runs and in Low Power Mode.
    func kick() {
        guard enabled, task == nil, RecordingStatus.shared.since == nil, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let model = self.model
        let store = library.library
        let candidates = store.entries.filter {
            done[$0.id] != Self.state($0) && !$0.isEmpty && Self.isReady($0, live: RecordingStatus.shared.folder)
        }
        let provider = provider(for: model)
        guard !candidates.isEmpty else {
            let next: Status = model == .off ? .off : problem(model, provider).map(Status.blocked) ?? .idle
            if case .failed = status {} else if status != next { status = next }
            return
        }
        let known = problem(model, provider)
        let enrich = self.enrich, gate = yes.gate, g = generation, aiModel = settings.settings.aiModel
        let isCurrent: @Sendable () async -> Bool = { [weak self] in await self?.isCurrent(g, model) ?? false }
        task = Task(priority: .utility) { [weak self] in
            // Not installed, no key, no model: said once, before any session.
            var trouble = known
            if trouble == nil, let provider, case .missing(let why) = await provider.availability() { trouble = why }
            for (i, entry) in candidates.enumerated() {
                guard let self, !Task.isCancelled, RecordingStatus.shared.since == nil else { break }
                let wants = trouble == nil && self.wantsName(entry, model) && self.maySend(entry, provider)
                if wants {
                    self.status = .running(title: entry.displayTitle, left: candidates.count - i)
                    self.current = entry.id
                }
                do {
                    let job = Job(entry: entry, library: store, model: wants ? model : .off, provider: wants ? provider : nil,
                                  aiModel: aiModel, consent: wants ? gate : .none, isCurrent: isCurrent)
                    let outcome = try await Self.background(.utility) { try await enrich(job) }
                    if case .written = outcome { await self.library.refresh() }
                } catch {
                    if !Task.isCancelled { self.status = .failed("\(entry.displayTitle): \(Self.text(error))") }
                }
                guard !Task.isCancelled else { return }
                self.done[entry.id] = Self.state(entry)
            }
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            self.current = nil
            if case .failed = self.status { return }
            self.status = model == .off ? .off : trouble.map(Status.blocked) ?? .idle
        }
    }

    private static func text(_ error: Error) -> String {
        (error as? AIFailure)?.description ?? "\(error)"
    }

    /// True when "Write again" needs a question first: an older session that the yes does not cover.
    func mustAsk(_ entry: LibraryEntry) -> Bool {
        guard model == .provider, entry.keptFromAI != true, let p = provider(for: model), p.leavesDevice else { return false }
        return !maySend(entry, p)
    }

    /// Writes the name and summary of one session again. `once` is a yes for this session only.
    func redo(_ entry: LibraryEntry, once: AIConsent? = nil) {
        let model = self.model
        guard model != .off else { return }
        let provider = provider(for: model)
        if let p = provider, p.leavesDevice {
            if entry.keptFromAI == true { status = .blocked("This session is kept away from AI services"); return }
            guard once?.covers(p) == true || maySend(entry, p) else { status = .blocked("Smart search waits for your yes to \(p.label)"); return }
        } else if let trouble = problem(model, provider) {
            status = .blocked(trouble)
            return
        }
        status = .running(title: entry.displayTitle, left: 1)
        current = entry.id
        let enrich = self.enrich, g = generation
        let gate: AIConsentGate = once.map { .fixed($0) } ?? yes.gate
        let job = Job(entry: entry, library: library.library, model: model, provider: provider, aiModel: settings.settings.aiModel,
                      consent: provider == nil ? .none : gate, isCurrent: { [weak self] in await self?.isCurrent(g, model) ?? false })
        redoing?.cancel()
        redoing = Task { [weak self] in
            do {
                _ = try await Self.background(.userInitiated) { try await enrich(job) }
                guard !Task.isCancelled else { return }
                self?.status = .idle
            } catch {
                guard !Task.isCancelled else { return }
                self?.status = .failed("\(entry.displayTitle): \(Self.text(error))")
            }
            self?.current = nil
            await self?.library.refresh()
        }
    }

    /// Work off the main thread that stops when its caller is cancelled.
    private static func background<T: Sendable>(_ priority: TaskPriority, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let task = Task.detached(priority: priority, operation: work)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// The sessions that a change to the provider would name now.
    func waitingForProvider() -> Int {
        library.library.entries.filter {
            !$0.isEmpty && $0.keptFromAI != true && Self.isReady($0, live: RecordingStatus.shared.folder) && wantsName($0, .provider)
        }.count
    }

    /// Why a session with a transcript has no summary.
    func reason(_ e: LibraryEntry) -> String {
        if case .blocked(let why) = status { return why }
        if model == .provider, let p = provider(for: model), p.leavesDevice {
            if e.keptFromAI == true { return "This session is kept away from AI services." }
            if !maySend(e, p) { return "It is older than your yes to \(p.label). “Write it” asks you first." }
        }
        if done[e.id] == Self.state(e) { return "Too little was said for a summary." }
        return "The summary is on its way."
    }

    /// One line for the sidebar and Settings: the writer and its state, never just "off".
    var statusText: String {
        switch status {
        case .off: return "Smart search · Off · Turn it on in Settings"
        case .idle: return "Smart search · \(writerName) · up to date"
        case .blocked(let why): return why
        case .running(_, let left): return "Smart search · \(writerName) · " + (left > 1 ? "naming \(left) sessions…" : "naming a session…")
        case .failed(let message): return message
        }
    }
}

/// The yes of the person, for jobs off the main thread. The worker sets it at each change.
final class ConsentBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: AIConsent?

    func set(_ v: AIConsent?) { lock.withLock { value = v } }
    func get() -> AIConsent? { lock.withLock { value } }
    /// A gate that reads the yes as it is at each call.
    var gate: AIConsentGate { AIConsentGate { [self] in get() } }
}
