#if canImport(Speech)
import AnnotateCore
import AVFoundation
import CoreMedia
import Foundation
import Speech

/// `SpeechRecognizing` with Apple SpeechAnalyzer and SpeechTranscriber.
///
/// - Runs on the device. No audio leaves the Mac.
/// - Final results only, with audio time ranges for each token.
/// - Downloads the speech model for the locale on first use.
public struct AppleSpeechRecognizer: SpeechRecognizing {
    /// Transcription runs after a recording stops, so it runs at low priority.
    public var priority: TaskPriority

    public init(priority: TaskPriority = .utility) {
        self.priority = priority
    }

    // MARK: Device and locale support

    public static var isAvailable: Bool { SpeechTranscriber.isAvailable }

    public static func supportedLocales() async -> [String] {
        await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }.sorted()
    }

    public static func installedLocales() async -> [String] {
        await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }.sorted()
    }

    /// The supported locale for a BCP 47 identifier. Nil means the system locale.
    public static func resolveLocale(_ identifier: String?) async throws -> Locale {
        guard isAvailable else { throw TranscriptionError.transcriberUnavailable }
        let wanted = identifier.map(Locale.init(identifier:)) ?? Locale.current
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
            throw TranscriptionError.unsupportedLocale(wanted.identifier(.bcp47), supported: await supportedLocales())
        }
        return locale
    }

    static func makeTranscriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                          attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    /// Downloads the speech model for the locale when it is not installed.
    /// Returns true when it downloaded.
    @discardableResult
    public static func prepareModel(for identifier: String?, progress: ProgressHandler? = nil) async throws -> Bool {
        let locale = try await resolveLocale(identifier)
        return try await prepareModel(for: locale, progress: progress)
    }

    @discardableResult
    static func prepareModel(for locale: Locale, progress: ProgressHandler?) async throws -> Bool {
        let id = locale.identifier(.bcp47)
        if await SpeechTranscriber.installedLocales.contains(where: { $0.identifier(.bcp47) == id }) {
            return false
        }
        await reserve(locale)
        let transcriber = makeTranscriber(locale)
        do {
            guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else {
                return false
            }
            let watcher = Task {
                while !Task.isCancelled {
                    progress?(.downloadingModel(locale: id, fraction: request.progress.fractionCompleted))
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            defer { watcher.cancel() }
            try await request.downloadAndInstall()
            progress?(.downloadingModel(locale: id, fraction: 1))
            return true
        } catch {
            throw TranscriptionError.modelDownloadFailed(error.localizedDescription)
        }
    }

    /// Keeps the model of the locale on the Mac. The system allows a few
    /// reserved locales. When the list is full, the oldest one is released.
    static func reserve(_ locale: Locale) async {
        let id = locale.identifier(.bcp47)
        let reserved = await AssetInventory.reservedLocales
        if reserved.contains(where: { $0.identifier(.bcp47) == id }) { return }
        do {
            try await AssetInventory.reserve(locale: locale)
        } catch {
            if let oldest = reserved.first {
                await AssetInventory.release(reservedLocale: oldest)
                _ = try? await AssetInventory.reserve(locale: locale)
            }
        }
    }

    /// Loads the speech model into this process, so the first transcript
    /// after a recording does not wait for it. Call it when a recording
    /// starts. It downloads nothing: a missing model is left for the run.
    /// The model then stays loaded for the life of the process.
    public static func prewarm(locale identifier: String?) async {
        guard isAvailable, let locale = try? await resolveLocale(identifier) else { return }
        let id = locale.identifier(.bcp47)
        guard await SpeechTranscriber.installedLocales.contains(where: { $0.identifier(.bcp47) == id }) else { return }
        let transcriber = makeTranscriber(locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber],
                                      options: SpeechAnalyzer.Options(priority: .utility,
                                                                      modelRetention: .processLifetime))
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        try? await analyzer.prepareToAnalyze(in: format)
        await analyzer.cancelAndFinishNow()
    }

    // MARK: SpeechRecognizing

    public func recognize(audioFile: URL, locale identifier: String?,
                          progress: ProgressHandler?) async throws -> [RecognizedPhrase] {
        let locale = try await Self.resolveLocale(identifier)
        try await Self.prepareModel(for: locale, progress: progress)

        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: audioFile)
        } catch {
            throw TranscriptionError.unreadableAudio(error.localizedDescription)
        }
        let duration = Double(file.length) / file.processingFormat.sampleRate
        guard duration > 0 else { return [] }

        let transcriber = Self.makeTranscriber(locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber],
                                      options: SpeechAnalyzer.Options(priority: priority, modelRetention: .processLifetime))
        async let phrases = Self.collect(transcriber, duration: duration, progress: progress)
        do {
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
        let result = try await phrases
        progress?(.transcribing(fraction: 1))
        return result
    }

    static func collect(_ transcriber: SpeechTranscriber, duration: Double,
                        progress: ProgressHandler?) async throws -> [RecognizedPhrase] {
        var phrases: [RecognizedPhrase] = []
        for try await result in transcriber.results {
            phrases.append(phrase(from: result))
            if duration > 0 {
                let done = result.resultsFinalizationTime.seconds / duration
                progress?(.transcribing(fraction: min(max(done.isFinite ? done : 0, 0), 1)))
            }
        }
        return phrases
    }

    /// Converts one result. Text without a time range (for example a comma)
    /// joins the token before it, so no text is lost.
    static func phrase(from result: SpeechTranscriber.Result) -> RecognizedPhrase {
        var tokens: [RecognizedToken] = []
        var untimedPrefix = ""
        for run in result.text.runs {
            let piece = String(result.text[run.range].characters)
            if let range = run.audioTimeRange, range.start.isNumeric, range.end.isNumeric {
                tokens.append(RecognizedToken(text: untimedPrefix + piece, start: range.start.seconds,
                                              end: range.end.seconds, confidence: run.transcriptionConfidence.map { Float($0) }))
                untimedPrefix = ""
            } else if tokens.isEmpty {
                untimedPrefix += piece
            } else {
                tokens[tokens.count - 1].text += piece
            }
        }
        let text = String(result.text.characters)
        let start = result.range.start.isNumeric ? result.range.start.seconds : (tokens.first?.start ?? 0)
        let end = result.range.end.isNumeric ? result.range.end.seconds : (tokens.last?.end ?? start)
        return RecognizedPhrase(text: text, start: start, end: end, tokens: tokens)
    }
}
#endif
