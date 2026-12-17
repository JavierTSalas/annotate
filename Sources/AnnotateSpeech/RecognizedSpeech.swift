import AnnotateCore
import Foundation

// The raw output of a speech recognizer, before it is put on the session clock.
// These types have no Apple-framework imports, so the mapping is easy to test
// with a fake recognizer.

/// One timed piece of a recognized phrase. Usually one word, sometimes a word
/// with its leading space or punctuation.
public struct RecognizedToken: Sendable, Equatable, Codable {
    public var text: String
    /// Seconds from the start of the audio file.
    public var start: Double
    public var end: Double
    /// 0 to 1, when the recognizer gives it. An unsure word that looks like a name is a
    /// candidate for the dictionary.
    public var confidence: Float?

    public init(text: String, start: Double, end: Double, confidence: Float? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
    }
}

/// One final result of a recognizer: a phrase with its time range in the file.
public struct RecognizedPhrase: Sendable, Equatable, Codable {
    public var text: String
    /// Seconds from the start of the audio file.
    public var start: Double
    public var end: Double
    /// Timed tokens. Empty when the recognizer gives no word times.
    public var tokens: [RecognizedToken]

    public init(text: String, start: Double, end: Double, tokens: [RecognizedToken] = []) {
        self.text = text
        self.start = start
        self.end = end
        self.tokens = tokens
    }
}

/// Progress of one transcription job.
public enum TranscriptionProgress: Sendable, Equatable {
    /// The speech model for the locale is downloading. Fraction from 0 to 1.
    case downloadingModel(locale: String, fraction: Double)
    /// Audio is being analyzed. Fraction of the file from 0 to 1.
    case transcribing(fraction: Double)
}

public typealias ProgressHandler = @Sendable (TranscriptionProgress) -> Void

/// Turns one audio file into phrases. The real one uses Apple SpeechAnalyzer.
/// Tests use a fake.
public protocol SpeechRecognizing: Sendable {
    /// - Parameters:
    ///   - audioFile: a mono audio file that `AVAudioFile` can read.
    ///   - locale: BCP 47 identifier, for example `en-US`. Nil means the system locale.
    func recognize(audioFile: URL, locale: String?, progress: ProgressHandler?) async throws -> [RecognizedPhrase]
}

/// Errors that a user can act on. Each message says what to do.
public enum TranscriptionError: Error, Equatable, LocalizedError {
    case transcriberUnavailable
    case unsupportedLocale(String, supported: [String])
    case modelDownloadFailed(String)
    case modelMissing(String)
    case permissionDenied
    case noRecording(String)
    case noAudioTracks(String)
    case trackNotFound(file: String, index: Int)
    case unreadableAudio(String)

    public var errorDescription: String? {
        switch self {
        case .transcriberUnavailable:
            return "On-device transcription is not available on this Mac. It needs macOS 26 and Apple silicon."
        case let .unsupportedLocale(locale, supported):
            let list = supported.prefix(12).joined(separator: ", ")
            return "Locale \(locale) is not supported for transcription. Set another one with `annotate settings set transcriptLocale <id>`. Supported: \(list)\(supported.count > 12 ? ", ..." : "")"
        case let .modelDownloadFailed(reason):
            return "The speech model did not download: \(reason). Check the network and try again."
        case let .modelMissing(name):
            return "\(name) is not on this Mac yet. Download it in Settings > Speech, or with `annotate transcribe --prepare --engine parakeet`."
        case .permissionDenied:
            return "Speech recognition is not allowed. Open System Settings > Privacy & Security > Speech Recognition and turn on Annotate."
        case let .noRecording(folder):
            return "The session has no recording: \(folder)"
        case let .noAudioTracks(file):
            return "The recording has no audio tracks: \(file)"
        case let .trackNotFound(file, index):
            return "Audio track \(index) is not in \(file)."
        case let .unreadableAudio(reason):
            return "The audio could not be read: \(reason)"
        }
    }
}
