import AnnotateCore
import AnnotateSpeech
import Foundation
import Observation

/// The optional speech model: is it here, is it on its way, and what went wrong.
///
/// Onboarding and Settings show the same state, so a download goes on while the person
/// does something else. Nothing here starts a download except `download()`, which only
/// a button calls.
@MainActor @Observable
final class SpeechModelCenter {
    enum State: Equatable {
        case absent
        case downloading(SpeechModelProgress)
        case ready
        case failed(String)
    }

    /// Tests put a center with a fake model here.
    static var shared = SpeechModelCenter(model: isTesting ? NoSpeechModel() : ParakeetModel(),
                                          canRun: { isTesting || ParakeetModel.canRun(locale: $0) })
    private static let isTesting = NSClassFromString("XCTestCase") != nil

    private(set) var state: State = .absent
    /// The space on the disk: the model, or the part of a stopped download.
    private(set) var bytesOnDisk: Int64 = 0

    /// Why Apple's recognizer wrote the last transcript although the model is here.
    private(set) var problem: String?

    @ObservationIgnored private let model: any SpeechModelInstalling
    @ObservationIgnored private let supports: (String?) -> Bool
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Only the newest download changes the state.
    @ObservationIgnored private var attempt = 0

    init(model: any SpeechModelInstalling, canRun: @escaping (String?) -> Bool = { _ in true }) {
        self.model = model
        supports = canRun
        refresh()
    }

    var downloadBytes: Int64 { model.downloadBytes }
    var isReady: Bool { state == .ready }
    var isDownloading: Bool { if case .downloading = state { return true }; return false }
    /// A stopped download goes on from here.
    var hasPart: Bool { !isReady && !isDownloading && bytesOnDisk > 1_000_000 }

    /// False on a Mac or for a language that the model does not know. Then nobody is asked.
    func canRun(locale: String?) -> Bool { supports(locale) }

    /// Reads the folder again, for example after `annotate transcribe --prepare`.
    func refresh() {
        guard !isDownloading else { return }
        if model.isInstalled() { state = .ready } else if state == .ready { state = .absent }
        bytesOnDisk = model.bytesOnDisk()
    }

    func fellBack(_ error: any Error) { problem = Self.words(error) }

    func download() {
        guard !isDownloading, !isReady else { return }
        problem = nil
        attempt += 1
        let mine = attempt, before = task, model = self.model
        state = .downloading(SpeechModelProgress(.starting, fraction: 0))
        let (steps, feed) = AsyncStream.makeStream(of: SpeechModelProgress.self, bufferingPolicy: .bufferingNewest(1))
        task = Task { [weak self] in
            await before?.value
            let work = Task.detached(priority: .userInitiated) {
                defer { feed.finish() }
                try await model.download { feed.yield($0) }
            }
            await withTaskCancellationHandler {
                for await step in steps {
                    guard let self, self.attempt == mine else { break }
                    self.state = .downloading(step)
                    // Bytes arrive hundreds of times a second. The bar moves 15 times.
                    try? await Task.sleep(for: .milliseconds(66))
                }
            } onCancel: { work.cancel() }
            let end = await work.result
            guard let self, self.attempt == mine else { return }
            switch end {
            case .success: self.state = .ready
            case .failure(let error): self.state = error is CancellationError ? .absent : .failed(Self.words(error))
            }
            self.bytesOnDisk = model.bytesOnDisk()
        }
    }

    /// Stops at once. What is on the disk stays, so the next download goes on from there.
    func cancel() {
        guard isDownloading else { return }
        attempt += 1
        task?.cancel()
        state = .absent
        bytesOnDisk = model.bytesOnDisk()
    }

    func remove() {
        guard !isDownloading else { return }
        let model = self.model, before = task
        state = .absent
        problem = nil
        bytesOnDisk = 0
        task = Task { [weak self] in
            await before?.value
            let end = await Task.detached(priority: .userInitiated) { try await model.remove() }.result
            guard let self, !self.isDownloading else { return }
            if case .failure(let error) = end { self.state = .failed("The model could not be removed. \(error.localizedDescription)") }
            self.bytesOnDisk = model.bytesOnDisk()
        }
    }

    /// Waits for the work that runs now. For tests.
    func settle() async { await task?.value }

    private static func words(_ error: any Error) -> String {
        if case let TranscriptionError.modelDownloadFailed(reason)? = error as? TranscriptionError { return reason }
        return error.localizedDescription
    }
}

/// What a test sees unless it brings its own fake: no model, no network, no folder.
struct NoSpeechModel: SpeechModelInstalling {
    let downloadBytes: Int64 = 632_000_000
    func isInstalled() -> Bool { false }
    func bytesOnDisk() -> Int64 { 0 }
    func download(progress: @escaping @Sendable (SpeechModelProgress) -> Void) async throws { throw CancellationError() }
    func remove() async throws {}
}

/// The words of the offer, the same in onboarding and in Settings.
@MainActor
enum SpeechModelCopy {
    static func megabytes(_ bytes: Int64) -> String { "\(Int((Double(bytes) / 1_000_000).rounded())) MB" }

    /// "Downloading, 214 of 632 MB"
    static func progress(_ p: SpeechModelProgress, total: Int64) -> String {
        switch p.phase {
        case .starting: return "Starting the download"
        case .downloading: return "\(Int((Double(total) * p.fraction / 1_000_000).rounded())) of \(megabytes(total))"
        case .preparing: return "Getting it ready for this Mac"
        }
    }

    static func button(_ center: SpeechModelCenter) -> String {
        if case .failed = center.state { return "Try Again" }
        return center.hasPart ? "Continue Download" : "Download \(megabytes(center.downloadBytes))"
    }

    /// Which recognizer writes the next transcript, and why.
    static func inUse(_ settings: AnnotateSettings, center: SpeechModelCenter) -> String {
        let name = ParakeetModel.name
        if !center.canRun(locale: settings.transcriptLocale) { return "Annotate uses Apple's recognizer. \(name) cannot run on this Mac in this language." }
        if !center.isReady { return "Annotate uses Apple's recognizer, because \(name) is not on this Mac." }
        if settings.speechEngine == .apple { return "Annotate uses Apple's recognizer, as you chose." }
        if let problem = center.problem { return "\(name) did not run for the last recording, so Apple's recognizer wrote it. \(problem)" }
        return "Annotate uses \(name)."
    }
}
