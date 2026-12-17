#if os(macOS)
import AnnotateCore
import AVFoundation
import FluidAudio
import Foundation

/// `SpeechRecognizing` with Parakeet Ultra (NVIDIA Parakeet, post-trained by Moondream) through FluidAudio.
///
/// - Runs on the Neural Engine of this Mac. No audio leaves the Mac.
/// - 25 European languages, found by itself.
/// - The words of the dictionary lift the scores while it listens, so names come out as they are written.
/// - The model is a one-time download, see `ParakeetModel`. Nothing here downloads.
public struct ParakeetRecognizer: SpeechRecognizing {
    public var vocabulary: [DictionaryTerm]
    public var model: ParakeetModel

    /// What the recognizer gets for the dictionary: see `RecognizerVocabulary` for the lift of
    /// each term and the parts of names.
    static func customTerms(_ vocabulary: [DictionaryTerm]) -> [CustomVocabularyTerm] {
        RecognizerVocabulary.entries(vocabulary, isKnownWord: { EnglishWords.contains($0) },
                                     isCommonName: { CommonNames.contains($0) }).map {
            CustomVocabularyTerm(text: $0.text, weight: $0.weight, aliases: $0.aliases.isEmpty ? nil : $0.aliases)
        }
    }

    public init(vocabulary: [DictionaryTerm] = [], model: ParakeetModel = ParakeetModel()) {
        self.vocabulary = vocabulary
        self.model = model
    }

    /// The two-letter language when the model knows it. Japanese, Korean and Chinese it does not.
    public static func language(_ locale: String?) -> String? {
        let code = String((locale ?? Locale.current.identifier).prefix { $0 != "-" && $0 != "_" }).lowercased()
        return Language(rawValue: code) == nil ? nil : code
    }

    /// Loads the model while a recording runs, so the transcript does not wait for it.
    public static func prewarm(_ model: ParakeetModel = ParakeetModel()) async {
        guard model.isInstalled() else { return }
        _ = try? await ParakeetEngine.shared.manager(model.folder)
    }

    // MARK: SpeechRecognizing

    public func recognize(audioFile: URL, locale identifier: String?, progress: AnnotateSpeech.ProgressHandler?) async throws -> [RecognizedPhrase] {
        guard model.isInstalled() else { throw TranscriptionError.modelMissing(ParakeetModel.name) }
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: audioFile) } catch {
            throw TranscriptionError.unreadableAudio(error.localizedDescription)
        }
        // The model needs 0.3 s of sound.
        guard Double(file.length) / file.processingFormat.sampleRate >= 0.3 else { return [] }
        // The right spelling only. A misheard form would gain too, and the model would write it
        // more often. `TranscriptFixer` puts those right after the recognizer.
        let terms = Self.customTerms(vocabulary)
        let words = try await ParakeetEngine.shared.transcribe(audioFile, folder: model.folder, terms: terms, locale: identifier, progress: progress)
        progress?(.transcribing(fraction: 1))
        return Self.phrases(words)
    }

    /// The pieces of the model are parts of words, with a space before a new word.
    static func phrases(_ tokens: [RecognizedToken]) -> [RecognizedPhrase] {
        guard let first = tokens.first, let last = tokens.last else { return [] }
        // One phrase: `SegmentBuilder` cuts it at sentences and pauses. It cuts after a token, so
        // the parts of one word go together first.
        var words: [RecognizedToken] = []
        for t in tokens {
            if let w = words.last, !t.text.hasPrefix(" ") {
                // A word is as sure as its least sure piece.
                let sure = [w.confidence, t.confidence].compactMap { $0 }.min()
                words[words.count - 1] = RecognizedToken(text: w.text + t.text, start: w.start, end: max(w.end, t.end), confidence: sure)
            } else {
                words.append(t)
            }
        }
        return [RecognizedPhrase(text: words.map(\.text).joined().trimmingCharacters(in: .whitespaces),
                                 start: first.start, end: last.end, tokens: words)]
    }
}

/// Holds the loaded model, so that it loads once, and runs one file at a time:
/// the words of the dictionary belong to the whole manager, not to a call.
actor ParakeetEngine {
    static let shared = ParakeetEngine()

    private var loaded: (folder: URL, manager: AsrManager)?
    private var queue: Task<Void, Never>?

    func manager(_ folder: URL) async throws -> AsrManager {
        if let loaded, loaded.folder == folder { return loaded.manager }
        // `load` would download what is missing. `loadLocal` has no network code.
        let models = try await Task.detached(priority: .userInitiated) { try AsrModels.loadLocal(from: folder, version: .ultra) }.value
        if let loaded, loaded.folder == folder { return loaded.manager }
        let manager = AsrManager()
        try await manager.loadModels(models)
        loaded = (folder, manager)
        return manager
    }

    func unload() { loaded = nil }

    func transcribe(_ file: URL, folder: URL, terms: [CustomVocabularyTerm], locale: String?,
                    progress: AnnotateSpeech.ProgressHandler?) async throws -> [RecognizedToken] {
        let before = queue
        let run = Task { () async throws -> [RecognizedToken] in
            await before?.value
            try Task.checkCancellation()
            let manager = try await self.manager(folder)
            await manager.setCustomVocabulary(terms)
            let language = locale.flatMap { Language(rawValue: String($0.prefix { $0 != "-" && $0 != "_" }).lowercased()) }
            let watcher = Task {
                for try await done in await manager.transcriptionProgressStream { progress?(.transcribing(fraction: min(max(done, 0), 1))) }
            }
            defer { watcher.cancel() }
            var state = try TdtDecoderState()
            let result = try await manager.transcribe(file, decoderState: &state, language: language)
            return (result.tokenTimings ?? []).compactMap { t in
                let text = t.token.replacingOccurrences(of: "\u{2581}", with: " ")
                guard !text.isEmpty, !["<blank>", "<pad>", "<unk>"].contains(text) else { return nil }
                return RecognizedToken(text: text, start: t.startTime, end: max(t.startTime, t.endTime), confidence: t.confidence)
            }
        }
        queue = Task { _ = try? await run.value }
        return try await withTaskCancellationHandler { try await run.value } onCancel: { run.cancel() }
    }
}
#endif
