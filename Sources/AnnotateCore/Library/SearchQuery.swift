import Foundation

/// What a person or an agent typed in the search field.
///
/// Free words all have to match, in any order and in any field, and a word
/// also matches the start of a longer one, so results come while typing.
/// `"two words"` is an exact phrase and `-word` leaves sessions out. Filters:
/// `with:dana`, `tag:billing` or `#billing`, `app:chrome`, `is:meeting`,
/// `has:ink|transcript|recording|notes`, `after:2026-12-01`, `before:7d`, `on:today`.
public struct SearchQuery: Sendable, Equatable {
    public struct Term: Sendable, Equatable {
        /// Folded words. More than one for a phrase, or for `lee@example.com`.
        public var words: [String]
        /// The last word also matches longer words. False for a quoted phrase.
        public var prefix: Bool
    }

    public enum Flag: String, Sendable { case meeting, pinned }
    public enum Has: String, Sendable { case ink, transcript, recording, notes }

    public var terms: [Term] = []
    public var excluded: [Term] = []
    public var people: [String] = []
    public var tags: [String] = []
    public var apps: [String] = []
    public var flags: [Flag] = []
    public var has: [Has] = []
    public var after: Date?
    public var before: Date?

    public var isEmpty: Bool { terms.isEmpty && excluded.isEmpty && !hasFilters }
    public var hasFilters: Bool {
        !people.isEmpty || !tags.isEmpty || !apps.isEmpty || !flags.isEmpty || !has.isEmpty || after != nil || before != nil
    }

    public init(_ text: String, now: Date = Date(), calendar: Calendar = .current) {
        for (raw, quoted) in Self.pieces(text) {
            if !quoted, let colon = raw.firstIndex(of: ":"), raw.index(after: colon) < raw.endIndex {
                let key = raw[..<colon].lowercased()
                let value = String(raw[raw.index(after: colon)...])
                if take(key: key, value: value, now: now, calendar: calendar) { continue }
            }
            if !quoted, raw.hasPrefix("#"), raw.count > 1 { tags.append(Self.fold(String(raw.dropFirst()))); continue }
            let out = !quoted && raw.hasPrefix("-") && raw.count > 1
            let words = Self.words(out ? String(raw.dropFirst()) : raw)
            guard !words.isEmpty else { continue }
            let term = Term(words: words, prefix: !quoted)
            if out { excluded.append(term) } else { terms.append(term) }
        }
    }

    private mutating func take(key: String, value: String, now: Date, calendar: Calendar) -> Bool {
        switch key {
        case "with", "person", "people", "from": people.append(Self.fold(value))
        case "tag", "topic": tags.append(Self.fold(value))
        case "app", "site": apps.append(Self.fold(value))
        case "is":
            guard let f = Flag(rawValue: value.lowercased()) ?? (value.lowercased() == "meetings" ? .meeting : nil) else { return false }
            flags.append(f)
        case "has":
            let v = value.lowercased()
            guard let h = Has(rawValue: v) ?? (v == "moments" || v == "moment" ? .ink : v == "video" ? .recording : nil) else { return false }
            has.append(h)
        case "after", "since":
            guard let d = Self.day(value, now: now, calendar: calendar) else { return false }
            after = d
        case "before", "until":
            guard let d = Self.day(value, now: now, calendar: calendar) else { return false }
            before = d
        case "on":
            guard let d = Self.day(value, now: now, calendar: calendar) else { return false }
            after = d
            before = calendar.date(byAdding: .day, value: 1, to: d)
        default: return false
        }
        return true
    }

    /// The start of a day: `2026-12-01`, `today`, `yesterday`, `monday`, `7d` or `2w` ago.
    static func day(_ text: String, now: Date, calendar: Calendar) -> Date? {
        let t = text.lowercased()
        let today = calendar.startOfDay(for: now)
        if t == "today" { return today }
        if t == "yesterday" { return calendar.date(byAdding: .day, value: -1, to: today) }
        if let unit = t.last, "dw".contains(unit), let n = Int(t.dropLast()) {
            return calendar.date(byAdding: .day, value: -n * (unit == "w" ? 7 : 1), to: today)
        }
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if let i = names.firstIndex(where: { t.count >= 3 && $0.hasPrefix(t) }) {
            let back = (calendar.component(.weekday, from: today) - 1 - i + 7) % 7
            return calendar.date(byAdding: .day, value: -back, to: today)
        }
        let parts = t.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, parts[0] > 1900, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Splits at spaces, and keeps `"quoted text"` together.
    static func pieces(_ text: String) -> [(text: String, quoted: Bool)] {
        var out: [(String, Bool)] = []
        var current = "", inQuote = false
        func close(_ quoted: Bool) {
            if !current.isEmpty { out.append((current, quoted)) }
            current = ""
        }
        for ch in text {
            if ch == "\"" || ch == "“" || ch == "”" {
                close(inQuote)
                inQuote.toggle()
            } else if ch.isWhitespace && !inQuote {
                close(false)
            } else {
                current.append(ch)
            }
        }
        // An open quote is still being typed: treat it as plain words.
        if inQuote { for w in current.split(whereSeparator: \.isWhitespace) { out.append((String(w), false)) } } else { close(false) }
        return out
    }

    /// Lowercase, without accents.
    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    /// The words of a text as the index cuts them: letters and digits.
    public static func words(_ text: String) -> [String] {
        fold(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The word and its plain form, so that "meetings" finds "meeting" and back.
    static func forms(_ word: String) -> [String] {
        guard word.count >= 5, word.allSatisfy(\.isLetter) else { return [word] }
        for ending in ["ings", "ing", "ies", "ed", "es", "s"] where word.hasSuffix(ending) {
            let stem = String(word.dropLast(ending.count))
            guard stem.count >= 4 else { continue }
            return [word, stem]
        }
        return [word]
    }

    /// The FTS5 text of one term.
    static func fts(_ term: Term, columns: String? = nil) -> String {
        func quote(_ w: String) -> String { "\"" + w.replacingOccurrences(of: "\"", with: "") + "\"" }
        let body: String
        if term.words.count == 1, term.prefix {
            let forms = forms(term.words[0]).map { quote($0) + "*" }
            body = forms.count == 1 ? forms[0] : "(" + forms.joined(separator: " OR ") + ")"
        } else {
            body = quote(term.words.joined(separator: " ")) + (term.prefix ? "*" : "")
        }
        return columns.map { "{\($0)} : \(body)" } ?? body
    }

    /// True when a text has every free word of the query.
    public func matches(allIn text: String) -> Bool {
        guard !terms.isEmpty else { return false }
        let have = Self.words(text)
        return terms.allSatisfy { Self.found($0, in: have) }
    }

    /// How many of the free words a text has.
    func score(_ text: String) -> Int {
        let have = Self.words(text)
        return terms.reduce(0) { $0 + (Self.found($1, in: have) ? 1 : 0) }
    }

    static func found(_ term: Term, in have: [String]) -> Bool {
        if term.words.count == 1 {
            let w = term.words[0]
            return term.prefix ? forms(w).contains { f in have.contains { $0.hasPrefix(f) } } : have.contains(w)
        }
        guard have.count >= term.words.count else { return false }
        return (0...(have.count - term.words.count)).contains { i in
            term.words.enumerated().allSatisfy { j, w in
                term.prefix && j == term.words.count - 1 ? have[i + j].hasPrefix(w) : have[i + j] == w
            }
        }
    }

    /// The words to highlight in a title, a snippet or a transcript.
    public var highlights: [String] { Array(Set(terms.flatMap { $0.words.flatMap(Self.forms) })).sorted { $0.count > $1.count } }

    /// The filters that a library row answers by itself.
    public func accepts(_ e: LibraryEntry, isMeeting: Bool) -> Bool {
        if let after, e.startedAt.date < after { return false }
        if let before, e.startedAt.date >= before { return false }
        if flags.contains(.meeting), !isMeeting { return false }
        for p in people where !e.people.contains(where: {
            Self.fold($0.label + " " + ($0.email ?? "") + " " + $0.shortLabel).contains(p)
        }) { return false }
        let tagText = ((e.insights?.tags ?? []) + (e.insights?.topics ?? [])).map(Self.fold)
        for t in tags where !tagText.contains(where: { $0.hasPrefix(t) || $0.contains(" " + t) }) { return false }
        for a in apps where !Self.fold((e.screens ?? []).joined(separator: " ") + " " + (e.context ?? "")).contains(a) { return false }
        for h in has {
            switch h {
            case .ink: if e.moments == 0 { return false }
            case .transcript: if !e.hasTranscript { return false }
            case .recording: if !e.hasRecording { return false }
            case .notes: if e.actionItems == 0 && (e.insights?.actionItems ?? []).isEmpty { return false }
            }
        }
        return true
    }
}
