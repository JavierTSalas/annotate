import Foundation

/// Reads a time that a person or an agent typed, and turns it into UTC.
///
/// Accepted spellings:
///
/// | Input | Meaning |
/// | --- | --- |
/// | `2026-12-17T04:52:13.480Z`, `2026-12-17T04-52-13.480Z` | UTC instant (any session spelling) |
/// | `04:52`, `04:52:13`, `04:52:13.480`, optional `Z` | UTC clock time on the day of the session |
/// | `+00:03:14`, `+03:14`, `+194s`, `+194.5s`, `+1500ms` | Offset into the first recording of the session |
/// | `video:00:03:14` | The same as `+00:03:14` |
///
/// A clock time before the session start moves to the next day, so a
/// meeting that crosses midnight UTC still resolves.
public enum AgentTime {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case unreadable(String)
        case noRecording(String)

        public var description: String {
            switch self {
            case .unreadable(let t):
                return "Cannot read the time \"\(t)\". Use UTC (2026-12-17T04:52:13Z), a clock time (04:52), or a video offset (+00:03:14)."
            case .noRecording(let t):
                return "The time \"\(t)\" is a video offset, but the session has no recording."
            }
        }
    }

    /// `04:52:13Z`
    public static func clock(_ stamp: UTCStamp) -> String { SessionMarkdown.shortTime(stamp) }

    public static func resolve(_ raw: String, in manifest: SessionManifest, recording file: String? = nil) throws -> UTCStamp {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if let stamp = UTCStamp(text) { return stamp }

        var offsetText: Substring?
        if text.hasPrefix("+") { offsetText = text.dropFirst() }
        else if text.lowercased().hasPrefix("video:") { offsetText = text.dropFirst(6) }
        if let offsetText {
            guard let ms = parseDuration(String(offsetText)) else { throw Failure.unreadable(raw) }
            let rec = file.flatMap { f in manifest.recordings.first { $0.file == f } } ?? manifest.recordings.first
            guard let rec else { throw Failure.noRecording(raw) }
            return rec.startedAt.advanced(byMilliseconds: ms)
        }

        let clock = text.hasSuffix("Z") || text.hasSuffix("z") ? String(text.dropLast()) : text
        guard let msOfDay = parseClock(clock) else { throw Failure.unreadable(raw) }
        let dayMs: Int64 = 86_400_000
        let start = manifest.startedAt.millisecondsSinceEpoch
        let dayStart = start - ((start % dayMs) + dayMs) % dayMs
        var candidate = dayStart + msOfDay
        // Allow a minute of slack before the start; otherwise the time is on the next day.
        if candidate < start - 60_000 { candidate += dayMs }
        return UTCStamp(millisecondsSinceEpoch: candidate)
    }

    /// `HH:MM`, `HH:MM:SS` or `HH:MM:SS.mmm` to milliseconds since midnight.
    static func parseClock(_ text: String) -> Int64? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let h = Int64(parts[0]), let m = Int64(parts[1]), (0...23).contains(h), (0...59).contains(m),
              parts[0].count <= 2, parts[1].count == 2 else { return nil }
        var ms = (h * 3600 + m * 60) * 1000
        if parts.count == 3 {
            guard let s = seconds(String(parts[2])), s < 60_000 else { return nil }
            ms += s
        }
        return ms
    }

    /// `HH:MM:SS(.mmm)`, `MM:SS(.mmm)`, `194s`, `194.5s`, `1500ms` or a bare number of seconds.
    public static func parseDuration(_ text: String) -> Int64? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        if t.hasSuffix("ms") { return Int64(t.dropLast(2)).flatMap { $0 >= 0 ? $0 : nil } }
        if t.hasSuffix("s") { return seconds(String(t.dropLast())) }
        let parts = t.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        switch parts.count {
        case 1: return seconds(parts[0])
        case 2:
            guard let m = Int64(parts[0]), m >= 0, let s = seconds(parts[1]), s < 60_000 else { return nil }
            return m * 60_000 + s
        case 3:
            guard let h = Int64(parts[0]), h >= 0, let m = Int64(parts[1]), (0...59).contains(m),
                  let s = seconds(parts[2]), s < 60_000 else { return nil }
            return (h * 3600 + m * 60) * 1000 + s
        default: return nil
        }
    }

    /// `13`, `13.4`, `13.480` to milliseconds.
    private static func seconds(_ text: String) -> Int64? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, let whole = Int64(parts[0]), whole >= 0, parts[0].allSatisfy(\.isASCII) else { return nil }
        var ms = whole * 1000
        if parts.count == 2 {
            let frac = parts[1]
            guard !frac.isEmpty, frac.count <= 3, frac.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            ms += Int64(frac.padding(toLength: 3, withPad: "0", startingAt: 0))!
        }
        return ms
    }
}
