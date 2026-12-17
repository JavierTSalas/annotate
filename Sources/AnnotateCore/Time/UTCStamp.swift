import Foundation

/// A UTC instant with millisecond precision.
///
/// One type gives every spelling that a session uses:
/// - JSON:        `2026-12-17T04:52:13.480Z` (RFC 3339)
/// - File names:  `2026-12-17T04-52-13.480Z` (no colons, legal on Windows and Drive)
/// - Folders:     `2026-12-17T04-52-13Z`     (second precision)
///
/// All spellings sort in time order. Formatting is done by hand so that the
/// output is the same on every platform and locale.
public struct UTCStamp: Hashable, Comparable, Sendable {
    public let millisecondsSinceEpoch: Int64

    public init(millisecondsSinceEpoch: Int64) {
        self.millisecondsSinceEpoch = millisecondsSinceEpoch
    }

    public init(date: Date) {
        self.init(millisecondsSinceEpoch: Int64((date.timeIntervalSince1970 * 1000).rounded()))
    }

    public static func now() -> UTCStamp { UTCStamp(date: Date()) }

    public var date: Date {
        Date(timeIntervalSince1970: Double(millisecondsSinceEpoch) / 1000)
    }

    public static func < (a: UTCStamp, b: UTCStamp) -> Bool {
        a.millisecondsSinceEpoch < b.millisecondsSinceEpoch
    }

    public func advanced(byMilliseconds delta: Int64) -> UTCStamp {
        UTCStamp(millisecondsSinceEpoch: millisecondsSinceEpoch + delta)
    }

    public func milliseconds(since other: UTCStamp) -> Int64 {
        millisecondsSinceEpoch - other.millisecondsSinceEpoch
    }

    // MARK: Spellings

    /// `2026-12-17T04:52:13.480Z`
    public var rfc3339: String { format(timeSeparator: ":", milliseconds: true) }

    /// `2026-12-17T04-52-13.480Z`
    public var fileName: String { format(timeSeparator: "-", milliseconds: true) }

    /// `2026-12-17T04-52-13Z`
    public var folderName: String { format(timeSeparator: "-", milliseconds: false) }

    /// Parses any of the three spellings. Returns nil for anything else.
    public init?(_ text: String) {
        guard text.hasSuffix("Z") else { return nil }
        var groups: [Int64] = []
        var current = ""
        for ch in text.dropLast() {
            if ch.isASCII, ch.isNumber {
                current.append(ch)
            } else if ch == "-" || ch == ":" || ch == "T" || ch == "." {
                guard !current.isEmpty, let v = Int64(current) else { return nil }
                groups.append(v)
                current = ""
            } else {
                return nil
            }
        }
        guard !current.isEmpty, let last = Int64(current) else { return nil }
        let lastDigits = current.count
        groups.append(last)
        guard groups.count == 6 || groups.count == 7 else { return nil }
        if groups.count == 7, lastDigits != 3 { return nil }
        let (y, mo, d, h, mi, s) = (groups[0], groups[1], groups[2], groups[3], groups[4], groups[5])
        let ms = groups.count == 7 ? groups[6] : 0
        guard (1...12).contains(mo), (1...31).contains(d), (0...23).contains(h),
              (0...59).contains(mi), (0...59).contains(s) else { return nil }
        let days = UTCStamp.daysFromCivil(year: y, month: mo, day: d)
        let seconds = days * 86_400 + h * 3_600 + mi * 60 + s
        self.init(millisecondsSinceEpoch: seconds * 1000 + ms)
        // Reject dates that do not exist, for example February 31.
        guard UTCStamp.civil(fromDays: days) == Civil(year: y, month: mo, day: d) else { return nil }
    }

    private func format(timeSeparator sep: String, milliseconds: Bool) -> String {
        let ms = millisecondsSinceEpoch
        let totalSeconds = Int64((Double(ms) / 1000).rounded(.down))
        let milli = ms - totalSeconds * 1000
        let days = Int64((Double(totalSeconds) / 86_400).rounded(.down))
        let secondOfDay = totalSeconds - days * 86_400
        let c = UTCStamp.civil(fromDays: days)
        func pad(_ v: Int64, _ width: Int) -> String {
            let s = String(v)
            return String(repeating: "0", count: max(0, width - s.count)) + s
        }
        var out = "\(pad(c.year, 4))-\(pad(c.month, 2))-\(pad(c.day, 2))T"
        out += "\(pad(secondOfDay / 3600, 2))\(sep)\(pad(secondOfDay % 3600 / 60, 2))\(sep)\(pad(secondOfDay % 60, 2))"
        if milliseconds { out += ".\(pad(milli, 3))" }
        return out + "Z"
    }

    // MARK: Civil calendar (proleptic Gregorian, algorithms by Howard Hinnant)

    private struct Civil: Equatable { var year: Int64; var month: Int64; var day: Int64 }

    private static func daysFromCivil(year: Int64, month: Int64, day: Int64) -> Int64 {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static func civil(fromDays days: Int64) -> Civil {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        return Civil(year: yoe + era * 400 + (month <= 2 ? 1 : 0), month: month, day: day)
    }
}

extension UTCStamp: Codable {
    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let stamp = UTCStamp(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Not a UTC stamp: \(text)"))
        }
        self = stamp
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rfc3339)
    }
}

extension UTCStamp: CustomStringConvertible {
    public var description: String { rfc3339 }
}

/// Maps a monotonic clock to UTC through one anchor.
///
/// A session reads the wall clock once. Every later time is the anchor plus a
/// monotonic offset, so a clock adjustment during a meeting cannot move
/// screenshots against the video.
public struct ClockAnchor: Sendable, Equatable, Codable {
    public let utc: UTCStamp
    /// Monotonic time of the anchor, in milliseconds.
    public let monotonicMs: Int64

    public init(utc: UTCStamp, monotonicMs: Int64) {
        self.utc = utc
        self.monotonicMs = monotonicMs
    }

    public func utc(atMonotonicMs ms: Int64) -> UTCStamp {
        utc.advanced(byMilliseconds: ms - monotonicMs)
    }
}
