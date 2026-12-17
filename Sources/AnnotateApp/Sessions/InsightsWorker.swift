import AnnotateCore
import Foundation
import Observation

/// Makes insights for the sessions that need them, one at a time, in the
/// background, with the model of the `session_insights_model` setting.
@MainActor
@Observable
final class InsightsWorker {
    enum Status: Equatable {
        case off
        case idle
        case missingClaude
        case running(title: String, left: Int)
        case failed(String)
    }

    private(set) var status: Status = .off
    @ObservationIgnored private let library: LibraryModel
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Sessions that failed in this run of the app. They are not retried until a restart or a model change.
    @ObservationIgnored private var failedIds: Set<String> = []
    @ObservationIgnored var locate: () -> URL? = { ClaudeLocator.find() }

    init(library: LibraryModel, settings: SettingsStore = .shared) {
        self.library = library
        self.settings = settings
        status = settings.settings.sessionInsightsModel == .off ? .off : .idle
    }

    var model: InsightsModel { settings.settings.sessionInsightsModel }

    func setModel(_ m: InsightsModel) {
        settings.update { $0.sessionInsightsModel = m }
        failedIds = []
        task?.cancel()
        task = nil
        status = m == .off ? .off : .idle
        kick()
    }

    /// Starts work when the setting is on and a session needs insights.
    func kick() {
        guard task == nil else { return }
        let model = self.model
        guard model != .off else { status = .off; return }
        let pending = library.library.entries.filter { $0.needsInsights && !failedIds.contains($0.id) }
        guard !pending.isEmpty else {
            if case .running = status { status = .idle }
            if status == .off { status = .idle }
            return
        }
        guard let exe = locate() else { status = .missingClaude; return }
        let runner = ClaudeCodeRunner(executable: exe, model: model)
        task = Task { [weak self] in
            for (i, entry) in pending.enumerated() {
                guard let self, !Task.isCancelled else { return }
                self.status = .running(title: entry.displayTitle, left: pending.count - i)
                do {
                    try await InsightsMaker.make(folder: entry.folder, runner: runner)
                } catch {
                    self.failedIds.insert(entry.id)
                    self.status = .failed("\(entry.displayTitle): \(error)")
                }
                await self.library.refresh()
            }
            guard let self else { return }
            self.task = nil
            if case .running = self.status { self.status = .idle }
        }
    }

    /// Makes the insights of one session again.
    func redo(_ entry: LibraryEntry) {
        guard model != .off, let exe = locate() else { status = model == .off ? .off : .missingClaude; return }
        let runner = ClaudeCodeRunner(executable: exe, model: model)
        status = .running(title: entry.displayTitle, left: 1)
        Task { [weak self] in
            do {
                try await InsightsMaker.make(folder: entry.folder, runner: runner)
                self?.status = .idle
            } catch {
                self?.status = .failed("\(entry.displayTitle): \(error)")
            }
            await self?.library.refresh()
        }
    }

    var statusText: String {
        switch status {
        case .off: return "Smart search is off"
        case .idle: return "Smart search: \(model.label)"
        case .missingClaude: return "Claude Code not found. Install it or set ANNOTATE_CLAUDE_PATH."
        case .running(let title, let left): return "Indexing \(title)" + (left > 1 ? " and \(left - 1) more" : "") + "…"
        case .failed(let message): return message
        }
    }
}
