import Foundation

/// Merges the two transcripts of a recording into one timeline.
///
/// Each audio track is transcribed alone: the microphone is "me" and system
/// audio is "others". When the meeting plays through speakers, the microphone
/// hears the other people again. Those echo lines repeat a system line at the
/// same time, so the merger drops them.
public enum TranscriptMerger {
    public static func merge(microphone: [TranscriptSegment], system: [TranscriptSegment],
                             echoWindowMs: Int64 = 3_000, echoSimilarity: Double = 0.7) -> [TranscriptSegment] {
        // The two tracks are cut into lines on their own, so one microphone
        // line can repeat the end of one system line and the start of the
        // next. Compare it with all system lines near it together.
        let kept = microphone.filter { mic in
            let near = system.filter { overlaps(mic, $0, slackMs: echoWindowMs) }
            guard !near.isEmpty else { return true }
            let heard = near.map(\.text).joined(separator: " ")
            return containment(of: mic.text, in: heard) < echoSimilarity
        }
        return (kept + system).sorted {
            ($0.startedAt, $0.speaker.rawValue) < ($1.startedAt, $1.speaker.rawValue)
        }
    }

    /// The segments that overlap the window around a moment.
    public static func saidAround(_ segments: [TranscriptSegment], moment: Moment,
                                  beforeMs: Int64 = 20_000, afterMs: Int64 = 5_000) -> [TranscriptSegment] {
        let from = moment.startedAt.advanced(byMilliseconds: -beforeMs)
        let to = moment.endedAt.advanced(byMilliseconds: afterMs)
        return segments.filter { $0.endedAt >= from && $0.startedAt <= to }
    }

    static func overlaps(_ a: TranscriptSegment, _ b: TranscriptSegment, slackMs: Int64) -> Bool {
        a.startedAt <= b.endedAt.advanced(byMilliseconds: slackMs)
            && b.startedAt <= a.endedAt.advanced(byMilliseconds: slackMs)
    }

    /// The share of the words of `a` that also occur in `b`. Short lines
    /// (fewer than 3 words) never count as echo.
    static func containment(of a: String, in b: String) -> Double {
        let wa = words(a), wb = Set(words(b))
        guard wa.count >= 3 else { return 0 }
        return Double(wa.filter(wb.contains).count) / Double(wa.count)
    }

    static func words(_ text: String) -> [String] {
        text.lowercased()
            .split { !($0.isLetter || $0.isNumber) }
            .map(String.init)
    }
}
