import Foundation

/// The audio cues of Annotate. One family: D major, a soft mallet, a small room.
///
/// The raw value is the key in the settings and in the file name.
public enum Cue: String, CaseIterable, Codable, Sendable {
    /// A recording starts: two rising notes, D5 then A5.
    case start
    /// A recording stops: the mirror, A5 then D5, with a longer tail.
    case stop
    /// A moment is saved: one soft, short tick.
    case moment
    /// The transcript has new words: one high A6 grace note.
    case newWords = "new_words"
    /// A problem: two low, muted notes.
    case error
    /// All checks pass: a short rising figure, D5, F#5, A5.
    case done
}

/// The samples of one cue: stereo, 48 kHz, in the range -1 to 1.
public struct CueSound: Sendable, Equatable {
    public var sampleRate: Double
    public var left: [Float]
    public var right: [Float]

    public init(sampleRate: Double, left: [Float], right: [Float]) {
        self.sampleRate = sampleRate
        self.left = left
        self.right = right
    }

    /// The length in milliseconds, to the nearest one.
    public var durationMs: Int {
        guard sampleRate > 0 else { return 0 }
        let seconds = Double(left.count) / sampleRate
        return Int((seconds * 1_000).rounded())
    }
}
