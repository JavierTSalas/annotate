#if os(macOS)
import AnnotateCore
import Foundation

/// Runs the second recognizer when the first one fails, so a recording still gets its transcript.
public struct FallbackRecognizer: SpeechRecognizing {
    let first: any SpeechRecognizing
    let second: any SpeechRecognizing
    let onFallback: @Sendable (any Error) -> Void

    public init(first: any SpeechRecognizing, second: any SpeechRecognizing, onFallback: @escaping @Sendable (any Error) -> Void) {
        self.first = first
        self.second = second
        self.onFallback = onFallback
    }

    public func recognize(audioFile: URL, locale: String?, progress: ProgressHandler?) async throws -> [RecognizedPhrase] {
        do {
            return try await first.recognize(audioFile: audioFile, locale: locale, progress: progress)
        } catch {
            // A stop is a stop, and a file that one cannot read the other cannot read either.
            if Task.isCancelled || error is CancellationError { throw error }
            if case .unreadableAudio? = error as? TranscriptionError { throw error }
            let phrases = try await second.recognize(audioFile: audioFile, locale: locale, progress: progress)
            onFallback(error)
            return phrases
        }
    }
}

/// Picks the recognizer for the setting.
public enum SpeechEngines {
    public struct Choice: Sendable {
        public var engine: AnnotateSettings.SpeechEngine
        public var recognizer: any SpeechRecognizing
    }

    /// The engine that can run now. Parakeet without its model, or for a language that it does
    /// not know, gives the recognizer of macOS: a recording always gets a transcript, and
    /// nothing downloads by itself.
    public static func engine(_ wanted: AnnotateSettings.SpeechEngine, locale: String?, installed: Bool) -> AnnotateSettings.SpeechEngine {
        wanted == .parakeet && installed && ParakeetRecognizer.language(locale) != nil ? .parakeet : .apple
    }

    /// `onFallback` runs when Parakeet could not do its work and Apple's recognizer did it.
    /// Nil gives the error of Parakeet instead.
    public static func choose(_ wanted: AnnotateSettings.SpeechEngine, locale: String?, dictionary: SmartDictionary = SmartDictionary(),
                              model: ParakeetModel = ParakeetModel(), onFallback: (@Sendable (any Error) -> Void)? = nil) -> Choice {
        switch engine(wanted, locale: locale, installed: wanted == .parakeet && model.isInstalled()) {
        case .parakeet:
            let parakeet = ParakeetRecognizer(vocabulary: dictionary.vocabulary(), model: model)
            guard let onFallback else { return Choice(engine: .parakeet, recognizer: parakeet) }
            return Choice(engine: .parakeet, recognizer: FallbackRecognizer(first: parakeet, second: AppleSpeechRecognizer(), onFallback: onFallback))
        // Apple's transcriber takes no word list: with one, the text was the same in every test file.
        // The dictionary still puts its known misheard forms right after it.
        case .apple: return Choice(engine: .apple, recognizer: AppleSpeechRecognizer())
        }
    }

    /// Loads the model of the engine while a recording runs.
    public static func prewarm(_ wanted: AnnotateSettings.SpeechEngine, locale: String?) async {
        let model = ParakeetModel()
        if engine(wanted, locale: locale, installed: wanted == .parakeet && model.isInstalled()) == .parakeet { return await ParakeetRecognizer.prewarm(model) }
        await AppleSpeechRecognizer.prewarm(locale: locale)
    }
}
#endif
