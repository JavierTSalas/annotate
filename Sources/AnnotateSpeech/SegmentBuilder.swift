import AnnotateCore
import Foundation

/// Puts recognized phrases on the session clock and cuts them into lines.
///
/// A recognizer result can be long: one result can hold a minute of speech.
/// A transcript line is more useful to an agent when it is one sentence,
/// because `saidAround` then picks the words near a moment and not a whole
/// paragraph. The builder cuts at the end of a sentence, at a pause, and at a
/// maximum length.
public struct SegmentBuilder: Sendable {
    /// A pause longer than this starts a new line.
    public var pauseSeconds: Double = 1.2
    /// A line never runs longer than this.
    public var maxLineSeconds: Double = 20

    public init(pauseSeconds: Double = 1.2, maxLineSeconds: Double = 20) {
        self.pauseSeconds = pauseSeconds
        self.maxLineSeconds = maxLineSeconds
    }

    /// - Parameters:
    ///   - phrases: recognizer output. Times are seconds in the audio file.
    ///   - speaker: who speaks on this track.
    ///   - recordingStartedAt: UTC of the first video frame.
    ///   - trackOffsetMs: where the audio file starts in the recording, in
    ///     milliseconds. Usually 0. It is not 0 when the first audio sample
    ///     comes after the first video frame.
    ///   - envelope: RMS level per frame of the audio file. When given, each
    ///     line is shrunk to the frames that hold sound, because a result
    ///     without word times starts where the result before it ended.
    public func segments(from phrases: [RecognizedPhrase], speaker: Speaker,
                         recordingStartedAt: UTCStamp, trackOffsetMs: Int64 = 0,
                         envelope: [Float] = [], envelopeFrameMs: Int = 20) -> [TranscriptSegment] {
        let lines = phrases.sorted { $0.start < $1.start }.flatMap(cut)
            .map { trim($0, envelope: envelope, frameMs: envelopeFrameMs) }
        return lines.compactMap { line in
            let text = Self.normalize(line.text)
            guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
            let startMs = trackOffsetMs + Self.ms(line.start)
            let endMs = max(startMs, trackOffsetMs + Self.ms(line.end))
            return TranscriptSegment(speaker: speaker,
                                     startedAt: recordingStartedAt.advanced(byMilliseconds: startMs),
                                     endedAt: recordingStartedAt.advanced(byMilliseconds: endMs),
                                     offsetMs: startMs,
                                     text: text)
        }
    }

    struct Line: Equatable {
        var text: String
        var start: Double
        var end: Double
    }

    /// Cuts one phrase into lines. A phrase without tokens stays one line.
    func cut(_ phrase: RecognizedPhrase) -> [Line] {
        let tokens = phrase.tokens.filter { !$0.text.isEmpty }
        guard !tokens.isEmpty else {
            return [Line(text: phrase.text, start: phrase.start, end: max(phrase.start, phrase.end))]
        }
        var lines: [Line] = []
        var current: Line?
        for token in tokens {
            if var line = current {
                let pause = token.start - line.end
                let tooLong = token.end - line.start > maxLineSeconds
                if pause > pauseSeconds || tooLong {
                    lines.append(line)
                    current = Line(text: token.text, start: token.start, end: token.end)
                } else {
                    line.text += token.text
                    line.end = max(line.end, token.end)
                    current = line
                }
            } else {
                current = Line(text: token.text, start: token.start, end: token.end)
            }
            if let line = current, Self.endsSentence(token.text) {
                lines.append(line)
                current = nil
            }
        }
        if let line = current { lines.append(line) }
        return lines
    }

    /// Shrinks a line to the frames that hold sound: frames at 15 % or more
    /// of the loudest frame of the line, plus one frame on each side. It never
    /// makes a line longer, and it keeps a line with no sound as it is.
    func trim(_ line: Line, envelope: [Float], frameMs: Int) -> Line {
        guard !envelope.isEmpty, frameMs > 0 else { return line }
        let frame = Double(frameMs) / 1000
        let first = max(0, Int(line.start / frame))
        let last = min(envelope.count - 1, Int((line.end / frame).rounded(.up)))
        guard first <= last else { return line }
        let region = envelope[first...last]
        guard let loudest = region.max(), loudest > 0.002 else { return line }
        let threshold = loudest * 0.15
        guard let on = region.firstIndex(where: { $0 >= threshold }),
              let off = region.lastIndex(where: { $0 >= threshold }) else { return line }
        var out = line
        out.start = max(line.start, Double(on - 1) * frame)
        out.end = min(line.end, Double(off + 2) * frame)
        if out.end < out.start { out.end = out.start }
        return out
    }

    static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return ".?!。？！…".contains(last)
    }

    /// One space between words, no space at the ends.
    static func normalize(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func ms(_ seconds: Double) -> Int64 {
        guard seconds.isFinite else { return 0 }
        return Int64((max(0, seconds) * 1000).rounded())
    }
}
