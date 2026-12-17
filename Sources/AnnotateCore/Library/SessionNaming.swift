import Foundation

/// Picks the title that a person sees, and the names of the two speakers.
public enum SessionTitle {
    /// A title that says nothing about the meeting: a Meet code such as
    /// `abc-defg-hij`, or the name of the meeting app. Any useful title wins over it.
    public static func isGeneric(_ title: String) -> Bool {
        // The list draws and sorts by title, so the common case must cost little:
        // a plain title longer than every generic name, with no "meet" in it, says something.
        if isPlain(title), title.utf8.count > longestGenericName, !hasMeet(title.utf8) { return false }
        let t = clean(title).lowercased()
        if t.isEmpty { return true }
        if ["meet", "google meet", "zoom", "zoom meeting", "microsoft teams", "teams", "meeting", "new meeting",
            "untitled", "untitled session"].contains(t) { return true }
        let core = t.replacingOccurrences(of: "meet - ", with: "").replacingOccurrences(of: "meet – ", with: "")
        let parts = core.split(separator: "-", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.map(\.count) == [3, 4, 3]
            && parts.allSatisfy { $0.allSatisfy { $0.isLetter && $0.isASCII } }
    }

    /// Without the browser's sound icon, the unread counter and stray spaces.
    public static func clean(_ title: String) -> String {
        if isPlain(title) { return title }
        var t = title
        for mark in ["🔊", "🔇", "🔴"] { t = t.replacingOccurrences(of: mark, with: "") }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("("), let close = t.firstIndex(of: ")") {
            let inner = t[t.index(after: t.startIndex)..<close]
            if !inner.isEmpty, inner.allSatisfy({ $0.isNumber || $0 == "+" }) {
                t = String(t[t.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return t
    }

    /// "untitled session", the longest name in the list of `isGeneric`.
    private static let longestGenericName = 16

    /// True when `clean` changes nothing: ASCII only, no space at an end, no "(3)" counter in front.
    /// The sound icons and the spaces of other scripts are not ASCII, so they take the full path.
    private static func isPlain(_ title: String) -> Bool {
        let bytes = title.utf8
        guard let first = bytes.first, let last = bytes.last else { return true }
        if first <= 0x20 || last <= 0x20 || first == UInt8(ascii: "(") { return false }
        return !bytes.contains { $0 >= 0x80 }
    }

    /// True when the ASCII text has "meet" in any case: the only way for a long title to be a Meet code.
    private static func hasMeet(_ bytes: String.UTF8View) -> Bool {
        var run = 0
        for b in bytes {
            let c = b | 0x20
            if c == UInt8(ascii: "m") {
                run = 1
            } else if (run == 1 || run == 2) && c == UInt8(ascii: "e") {
                run += 1
            } else if run == 3 && c == UInt8(ascii: "t") {
                return true
            } else {
                run = 0
            }
        }
        return false
    }

    /// A name from the first thing that someone said with content: "I don't see the
    /// link to join". It needs no model, so every session with words has a name at once.
    public static func spoken(_ transcript: [TranscriptSegment], maxWords: Int = 8) -> String? {
        var best: (text: String, score: Int)?
        for (i, seg) in transcript.prefix(60).enumerated() {
            for sentence in seg.text.split(whereSeparator: { ".?!\n".contains($0) }) {
                var words = sentence.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
                while let first = words.first, fillers.contains(SearchQuery.fold(first)) { words.removeFirst() }
                while let last = words.last, fillers.contains(SearchQuery.fold(last)) || linking.contains(SearchQuery.fold(last)) {
                    words.removeLast()
                }
                let content = words.filter { $0.count > 3 && !fillers.contains(SearchQuery.fold($0)) && !linking.contains(SearchQuery.fold($0)) }
                guard words.count >= 3, content.count >= 2 else { continue }
                // An early sentence wins, unless a later one says clearly more.
                let score = min(content.count, 5) * 3 - min(i, 12)
                if score > (best?.score ?? .min) { best = (shorten(words, maxWords), score) }
            }
        }
        guard let text = best?.text else { return nil }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private static func shorten(_ words: [String], _ limit: Int) -> String {
        guard words.count > limit else { return words.joined(separator: " ") }
        var cut = Array(words.prefix(limit))
        while cut.count > 3, let last = cut.last, linking.contains(SearchQuery.fold(last)) { cut.removeLast() }
        return cut.joined(separator: " ") + "…"
    }

    private static let fillers: Set<String> = [
        "um", "uh", "uhm", "hmm", "mm", "mhm", "ah", "oh", "okay", "ok", "so", "yeah", "yep", "yes", "no", "nope", "well", "like",
        "right", "alright", "hey", "hi", "hello", "sure", "and", "but", "then", "now", "just", "actually", "basically", "whoops", "oops", "cool", "great",
    ]
    private static let linking: Set<String> = [
        "a", "an", "the", "to", "of", "in", "on", "at", "for", "with", "and", "or", "but", "that", "this", "is", "are", "was",
        "my", "your", "our", "their", "its", "it's", "i", "we", "you", "they", "it", "from", "by", "as", "if", "when", "which", "want", "need", "because",
    ]

    /// The last resort: `Thursday 6:24 AM recording`.
    public static func byTime(_ start: UTCStamp, recording: Bool, timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timeZone
        f.setLocalizedDateFormatFromTemplate("EEEE jmm")
        return f.string(from: start.date).replacingOccurrences(of: ",", with: "") + (recording ? " recording" : " notes")
    }

    /// Where the session happened, from the screens it saw: the window that was
    /// in front the longest, for example `Rummage in Google Chrome`.
    public static func context(screens: [ScreenChange], moments: [Moment], end: UTCStamp?) -> String? {
        struct Seen { var ms: Int64 = 0; var app: String; var window: String? }
        var seen: [String: Seen] = [:]
        for (i, s) in screens.enumerated() {
            guard let app = s.app, !isSystem(s.bundleId, app) else { continue }
            let next = i + 1 < screens.count ? screens[i + 1].at : (end ?? s.at.advanced(byMilliseconds: 1_000))
            let window = s.window.map(clean)
            var e = seen[app + "\u{0}" + (window ?? "")] ?? Seen(app: app, window: window)
            e.ms += max(1, next.milliseconds(since: s.at))
            seen[app + "\u{0}" + (window ?? "")] = e
        }
        if seen.isEmpty {
            for m in moments {
                guard let sc = m.screen, let app = sc.app, !isSystem(sc.bundleId, app) else { continue }
                let window = sc.window.map(clean)
                var e = seen[app + "\u{0}" + (window ?? "")] ?? Seen(app: app, window: window)
                e.ms += 1
                seen[app + "\u{0}" + (window ?? "")] = e
            }
        }
        guard let top = seen.values.max(by: { $0.ms != $1.ms ? $0.ms < $1.ms : $0.app > $1.app }) else { return nil }
        guard let w = top.window, !w.isEmpty, w != top.app else { return top.app }
        return w.localizedCaseInsensitiveContains(top.app) ? w : "\(w) in \(top.app)"
    }

    /// Password prompts and notifications are not where the person worked.
    public static func isSystem(_ bundleId: String?, _ app: String) -> Bool {
        ["com.apple.SecurityAgent", "com.apple.UserNotificationCenter", "com.apple.loginwindow",
         "com.apple.ScreenSaver.Engine", "com.apple.dock", "com.apple.controlcenter"].contains(bundleId ?? "")
            || ["SecurityAgent", "UserNotificationCenter", "loginwindow"].contains(app)
    }
}

/// Who the two audio sides are. The microphone is the person who recorded.
/// The meeting audio is one named person in a 1:1, else "Others".
public struct SpeakerNames: Sendable, Equatable, Codable {
    public var me: String
    public var others: String

    public init(me: String = "Me", others: String = "Others") {
        self.me = me
        self.others = others
    }

    /// Names the other side only when it can be one person: an invitee who
    /// did not decline. With more people, one audio track cannot tell them apart.
    public init(people: [LibraryPerson]) {
        self.init()
        let there = people.filter { !$0.isSelf && $0.response != "declined" }
        if there.count == 1, let one = there.first, one.name != nil || one.email != nil { others = one.shortLabel }
    }

    public subscript(_ speaker: Speaker) -> String { speaker == .me ? me : others }
}
