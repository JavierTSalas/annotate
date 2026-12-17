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
    /// Sessions that this run of the app is done with: too little to say, or a failure.
    /// The value is the state of their words, so a new transcript gets a new try.
    @ObservationIgnored private var done: [String: String] = [:]
    /// Finds Claude Code. Only a model that uses Claude asks for it.
    @ObservationIgnored var locate: () -> URL? = { ClaudeLocator.find() }
    /// The work on one session. The tests put a fake here.
    typealias Enrich = @Sendable (LibraryEntry, SessionLibrary, InsightsModel, URL?) async throws -> SessionEnricher.Outcome
    @ObservationIgnored var enrich: Enrich = { try await SessionEnricher.enrich($0, library: $1, model: $2, claude: $3) }
    /// Off in the tests: nothing runs in the background.
    @ObservationIgnored var enabled = true

    init(library: LibraryModel, settings: SettingsStore = .shared) {
        self.library = library
        self.settings = settings
        status = settings.settings.sessionInsightsModel == .off ? .off : .idle
    }

    var model: InsightsModel { settings.settings.sessionInsightsModel }
    var hasClaude: Bool { locate() != nil }

    func setModel(_ m: InsightsModel) {
        settings.update { $0.sessionInsightsModel = m }
        done = [:]
        task?.cancel()
        task = nil
        current = nil
        status = m == .off ? .off : .idle
        kick()
    }

    /// The path to Claude Code for a model that uses it. Nil for "On this Mac": that
    /// writer keeps the words on this Mac, so it never sees Claude Code.
    private func claude(for m: InsightsModel) -> URL? { m.usesClaude ? locate() : nil }

    /// Why the chosen writer cannot run now. Nil when it can.
    private func problem(_ m: InsightsModel) -> String? {
        if m == .device { return OnDeviceInsights.problem }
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
        let claude = claude(for: model), enrich = self.enrich
        task = Task(priority: .utility) { [weak self] in
            for (i, entry) in candidates.enumerated() {
                guard let self, !Task.isCancelled, RecordingStatus.shared.since == nil else { break }
                let wants = self.wantsName(entry, model) && trouble == nil
                if wants {
                    self.status = .running(title: entry.displayTitle, left: candidates.count - i)
                    self.current = entry.id
                }
                do {
                    let outcome = try await Task.detached(priority: .utility) {
                        try await enrich(entry, store, wants ? model : .off, wants ? claude : nil)
                    }.value
                    if case .written = outcome { await self.library.refresh() }
                } catch {
                    if !Task.isCancelled { self.status = .failed("\(entry.displayTitle): \(error)") }
                }
                self.done[entry.id] = Self.state(entry)
            }
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            self.current = nil
            if case .failed = self.status { return }
            self.status = model == .off ? .off : trouble.map(Status.blocked) ?? .idle
        }
    }

    /// Writes the name and summary of one session again.
    func redo(_ entry: LibraryEntry) {
        let model = self.model
        if let trouble = problem(model) { status = .blocked(trouble); return }
        guard model != .off else { return }
        status = .running(title: entry.displayTitle, left: 1)
        current = entry.id
        let store = library.library, claude = claude(for: model), enrich = self.enrich
        Task { [weak self] in
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try await enrich(entry, store, model, claude)
                }.value
                self?.status = .idle
            } catch {
                self?.status = .failed("\(entry.displayTitle): \(error)")
            }
            self?.current = nil
            await self?.library.refresh()
        }
    }

    /// Why a session with a transcript has no summary.
    func reason(_ e: LibraryEntry) -> String {
        if case .blocked(let why) = status { return why }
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
