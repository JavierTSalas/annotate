import AnnotateCore
import AnnotateInsights
import Foundation
import Observation

/// Reads the text on screen, and writes names and summaries, for the sessions that
/// need it: one at a time, in the background, with the writer of the
/// `session_insights_model` setting.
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
    /// Finds Claude Code. Only a model that uses Claude asks for it.
    @ObservationIgnored var locate: () -> URL? = { ClaudeLocator.find() }
    /// The work on one session.
    struct Job: Sendable {
        var entry: LibraryEntry
        var library: SessionLibrary
        var model: InsightsModel
        /// Claude Code and the yes of the person. Both are nil for a model on this Mac.
        var claude: URL?
        var consent: TextConsent?
        /// False once the setting changed. The answer of an old setting is never saved.
        var isCurrent: @Sendable () async -> Bool
    }
    /// The tests put a fake here.
    @ObservationIgnored var enrich: @Sendable (Job) async throws -> SessionEnricher.Outcome = {
        try await SessionEnricher.enrich($0.entry, library: $0.library, model: $0.model, claude: $0.claude, consent: $0.consent, isCurrent: $0.isCurrent)
    }
    /// Goes up with each change of the writer or of a mark.
    @ObservationIgnored private var generation = 0
    /// Off in the tests: nothing runs in the background.
    @ObservationIgnored var enabled = true

    init(library: LibraryModel, settings: SettingsStore = .shared) {
        self.library = library
        self.settings = settings
        status = settings.settings.sessionInsightsModel == .off ? .off : .idle
    }

    var model: InsightsModel { settings.settings.sessionInsightsModel }
    var hasClaude: Bool { locate() != nil }

    /// Changes the writer. The work of the old one stops at once, and its answer is not kept.
    /// A writer that sends text off this Mac needs the yes of the person. A change to one
    /// that does not takes an old yes back.
    func setModel(_ m: InsightsModel, consent: TextConsent? = nil) {
        settings.update {
            $0.sessionInsightsModel = m
            $0.textConsent = m.provider == nil ? nil : consent ?? $0.textConsent
        }
        done = [:]
        restart()
    }

    /// Marks a session so that no AI service gets its text, or takes the mark away.
    func keepFromAI(_ on: Bool, _ entry: LibraryEntry) throws {
        try SessionPrivacy.set(on, folder: entry.folder)
        done[entry.id] = nil
        // It may be the one in work.
        restart()
    }

    /// The writer that is set but has no yes yet, for example after a change on the command line.
    var waitsForYes: InsightsModel? { model.provider != nil && settings.settings.textConsent?.provider != model.provider ? model : nil }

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

    /// The yes of the person covers the text of this session. Always true on this Mac.
    private func maySend(_ e: LibraryEntry, _ m: InsightsModel) -> Bool {
        guard let provider = m.provider else { return true }
        return e.keptFromAI != true && settings.settings.textConsent?.covers(provider: provider, startedAt: e.startedAt) == true
    }

    /// The path to Claude Code for a model that uses it. Nil for "On this Mac": that
    /// writer keeps the words on this Mac, so it never sees Claude Code.
    private func claude(for m: InsightsModel) -> URL? { m.usesClaude ? locate() : nil }

    /// Why the chosen writer cannot run now. Nil when it can.
    private func problem(_ m: InsightsModel) -> String? {
        if m == .device { return OnDeviceInsights.problem }
        if let provider = m.provider, settings.settings.textConsent?.provider != provider {
            return "Names wait for your yes to Claude"
        }
        if m.usesClaude, locate() == nil { return "Claude Code is not on this Mac. Install it, or pick “On this Mac”." }
        return nil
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
        guard !candidates.isEmpty else {
            let next: Status = model == .off ? .off : problem(model).map(Status.blocked) ?? .idle
            if case .failed = status {} else if status != next { status = next }
            return
        }
        let trouble = problem(model)
        let claude = trouble == nil ? claude(for: model) : nil, enrich = self.enrich, consent = settings.settings.textConsent, g = generation
        let isCurrent: @Sendable () async -> Bool = { [weak self] in await self?.isCurrent(g, model) ?? false }
        task = Task(priority: .utility) { [weak self] in
            for (i, entry) in candidates.enumerated() {
                guard let self, !Task.isCancelled, RecordingStatus.shared.since == nil else { break }
                let wants = trouble == nil && self.wantsName(entry, model) && self.maySend(entry, model)
                if wants {
                    self.status = .running(title: entry.displayTitle, left: candidates.count - i)
                    self.current = entry.id
                }
                do {
                    let job = Job(entry: entry, library: store, model: wants ? model : .off, claude: wants ? claude : nil,
                                  consent: wants && model.provider != nil ? consent : nil, isCurrent: isCurrent)
                    let outcome = try await Self.background(.utility) { try await enrich(job) }
                    if case .written = outcome { await self.library.refresh() }
                } catch {
                    if !Task.isCancelled { self.status = .failed("\(entry.displayTitle): \(error)") }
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

    /// True when "Write again" needs a question first: an older session that the yes does not cover.
    func mustAsk(_ entry: LibraryEntry) -> Bool { model.provider != nil && entry.keptFromAI != true && !maySend(entry, model) }

    /// Writes the name and summary of one session again. `once` is a yes for this session only.
    func redo(_ entry: LibraryEntry, once: TextConsent? = nil) {
        let model = self.model
        guard once != nil || maySend(entry, model) else {
            status = .blocked(entry.keptFromAI == true ? "This session is kept away from AI services" : "Names wait for your yes to Claude")
            return
        }
        if once == nil, let trouble = problem(model) { status = .blocked(trouble); return }
        guard model != .off else { return }
        status = .running(title: entry.displayTitle, left: 1)
        current = entry.id
        let enrich = self.enrich, g = generation
        let job = Job(entry: entry, library: library.library, model: model, claude: claude(for: model),
                      consent: model.provider == nil ? nil : once ?? settings.settings.textConsent,
                      isCurrent: { [weak self] in await self?.isCurrent(g, model) ?? false })
        redoing?.cancel()
        redoing = Task { [weak self] in
            do {
                _ = try await Self.background(.userInitiated) { try await enrich(job) }
                guard !Task.isCancelled else { return }
                self?.status = .idle
            } catch {
                guard !Task.isCancelled else { return }
                self?.status = .failed("\(entry.displayTitle): \(error)")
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

    /// The sessions that a change to this writer would name now.
    func waiting(for m: InsightsModel) -> Int {
        library.library.entries.filter {
            !$0.isEmpty && $0.keptFromAI != true && Self.isReady($0, live: RecordingStatus.shared.folder) && wantsName($0, m)
        }.count
    }

    /// Why a session with a transcript has no summary.
    func reason(_ e: LibraryEntry) -> String {
        if case .blocked(let why) = status { return why }
        if model.provider != nil, e.keptFromAI == true { return "This session is kept away from AI services." }
        if model.provider != nil, !maySend(e, model) { return "It is older than your yes to Claude. “Write it” asks you first." }
        if done[e.id] == Self.state(e) { return "Too little was said for a summary." }
        return "The summary is on its way."
    }

    /// One line for the sidebar and Settings.
    var statusText: String {
        switch status {
        case .off: return "Automatic names are off"
        case .idle: return "Names are up to date"
        case .blocked(let why): return why
        case .running(_, let left): return left > 1 ? "Naming \(left) sessions…" : "Naming a session…"
        case .failed(let message): return message
        }
    }
}
