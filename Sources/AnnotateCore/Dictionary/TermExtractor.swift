import Foundation

/// Finds the name-like words of a text that an agent wrote: code in backticks,
/// product names, acronyms and the names of people and things.
///
/// The rules prefer to miss a word over a wrong word: a term from agent text is
/// active at once, so a wrong one would clutter the dictionary. An agent that
/// wants a word in the dictionary for sure calls `add_dictionary_term`.
public enum TermExtractor {
    public struct Found: Sendable, Equatable {
        public var text: String
        public var kind: DictionaryTerm.Kind

        public init(_ text: String, _ kind: DictionaryTerm.Kind) {
            self.text = text
            self.kind = kind
        }
    }

    /// - Parameters:
    ///   - people: the names of the people of the meeting. A word that is one of them is a person.
    ///   - isKnownWord: a lexicon, for example the spelling checker of macOS. With it, a
    ///     lowercase word that the lexicon does not know is a term too (`kubectl`).
    public static func names(in text: String, people: [String] = [], isKnownWord: ((String) -> Bool)? = nil,
                             limit: Int = 40) -> [Found] {
        var found: [Found] = []
        var seen = Set<String>()
        func add(_ text: String, _ kind: DictionaryTerm.Kind) {
            let key = SmartDictionary.key(text)
            guard found.count < limit, text.count <= SmartDictionary.maxTermLength, seen.insert(key).inserted else { return }
            found.append(Found(text, kind))
        }

        let (prose, code) = splitCode(text)
        for span in code {
            for (i, raw) in span.split(whereSeparator: \.isWhitespace).enumerated() {
                // A flag such as `--force` is no name.
                guard !raw.hasPrefix("-"), !raw.contains("://") else { continue }
                let token = strip(String(raw))
                guard !token.isEmpty else { continue }
                for part in token.split(whereSeparator: { $0 == "/" || $0 == "=" || $0 == ":" || $0 == "," }).map({ strip(String($0)) }) {
                    guard part.filter(\.isLetter).count >= 2, !looksLikeAFile(part) else { continue }
                    if isIdentifier(part) {
                        add(part, .code)
                    } else if i == 0, part.count >= 3, part.allSatisfy({ $0.isLetter && $0.isLowercase }),
                              !SmartDictionary.commonWords.contains(part), isKnownWord?(part) != true {
                        // The command of a line of code, for example `kubectl`.
                        add(part, .code)
                    }
                }
            }
        }

        let names = PeopleNames(people)
        var run: [String] = []
        var runAtStart = false
        var shout: [String] = []
        var atStart = true
        var inQuote = false

        func endRun() {
            defer { run = [] }
            var words = run
            var started = runAtStart
            while let first = words.first, started, isLead(first) {
                words.removeFirst()
                started = false
            }
            // "Asked Priya": the first word has its capital from the sentence, and the rest is a person.
            if started, words.count >= 2, !names.has(words.joined(separator: " ")),
               names.has(words.dropFirst().joined(separator: " ")) {
                words.removeFirst()
                started = false
            }
            guard !words.isEmpty, words.count <= 3 else { return }
            let phrase = words.joined(separator: " ")
            if names.has(phrase) { return add(names.full(phrase) ?? phrase, .person) }
            if words.count == 1 {
                let w = words[0]
                if hasInnerCapital(w) { return add(w, .product) }
                // One capitalized word at the start of a sentence says nothing. A day or a month is no name.
                if started || calendarWords.contains(w.lowercased()) || isLead(w) { return }
                return add(w, .other)
            }
            if words.allSatisfy({ calendarWords.contains($0.lowercased()) || isLead($0) }) { return }
            add(phrase, words.contains(where: hasInnerCapital) ? .product : .other)
        }

        func endShout() {
            defer { shout = [] }
            // Three words in capitals are a quote or a heading, not acronyms.
            guard shout.count <= 2 else { return }
            for w in shout where w.count >= 2 && w.count <= 6 && !capsWords.contains(w) { add(w, .acronym) }
        }

        for line in prose.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            endRun(); endShout()
            atStart = true
            inQuote = false
            for raw in line.split(whereSeparator: \.isWhitespace) {
                var piece = String(raw)
                let quotes = piece.filter { "\"“”".contains($0) }.count
                let opensQuote = !inQuote && quotes > 0
                let wasInQuote = inQuote
                if quotes % 2 == 1 { inQuote.toggle() }
                // Quoted words repeat what a screen or a person said. They are not names.
                if wasInQuote || opensQuote {
                    endRun(); endShout()
                    atStart = false
                    continue
                }
                let opens = piece.first.map { "([{".contains($0) } ?? false
                let ends = piece.last.map { ".!?:;,)]}".contains($0) } ?? false
                let endsSentence = piece.last.map { ".!?:".contains($0) } ?? false
                if opens { endRun(); endShout(); atStart = true }
                piece = strip(piece)
                if let apostrophe = piece.firstIndex(where: { $0 == "'" || $0 == "’" }) { piece = String(piece[..<apostrophe]) }
                let letters = piece.filter(\.isLetter)

                if piece.isEmpty || letters.isEmpty {
                    endRun(); endShout()
                    // A list mark or a number starts a sentence: "- Fix it", "1. Fix it".
                    if piece.isEmpty, raw.allSatisfy({ "-*•–—#>".contains($0) }) { atStart = true }
                    else if piece.allSatisfy(\.isNumber), endsSentence { atStart = true }
                    else { atStart = false }
                    continue
                }

                let isShout = letters.count >= 2 && letters.allSatisfy(\.isUppercase) && piece.allSatisfy { $0.isLetter || $0.isNumber }
                let isCapitalized = piece.first!.isUppercase && piece.allSatisfy { $0.isLetter || $0 == "-" }
                    && piece.dropFirst().contains(where: \.isLowercase)
                if isShout && !piece.contains(where: \.isNumber) {
                    endRun()
                    shout.append(piece)
                } else if isIdentifier(piece) && !isCapitalized {
                    endRun(); endShout()
                    if !isItemId(piece) { add(piece, hasInnerCapital(piece) && !piece.contains(where: { "_-.".contains($0) }) ? .product : .code) }
                } else if isCapitalized {
                    endShout()
                    if run.isEmpty { runAtStart = atStart }
                    run.append(piece)
                } else {
                    endRun(); endShout()
                    if let isKnownWord, piece.count >= 4, piece.allSatisfy({ $0.isLetter && $0.isLowercase }),
                       !SmartDictionary.commonWords.contains(piece), !isKnownWord(piece) {
                        add(piece, .other)
                    }
                }
                if ends { endRun(); endShout() }
                atStart = endsSentence
            }
        }
        endRun(); endShout()
        return found
    }

    // MARK: Parts

    /// The text with each `code span` taken out, and the spans.
    static func splitCode(_ text: String) -> (prose: String, code: [String]) {
        var prose = "", code: [String] = [], span = ""
        var inside = false
        for ch in text {
            if ch == "`" {
                if inside {
                    if !span.isEmpty { code.append(span) }
                    span = ""
                    prose.append(" ")
                }
                inside.toggle()
            } else if inside {
                // A code span does not cross a line. An odd backtick is text.
                if ch.isNewline {
                    prose += span
                    prose.append(ch)
                    span = ""
                    inside = false
                } else {
                    span.append(ch)
                }
            } else {
                prose.append(ch)
            }
        }
        if inside { prose += span }
        return (prose, code)
    }

    /// The token without the punctuation and the Markdown marks around it.
    static func strip(_ token: String) -> String {
        let edge = CharacterSet(charactersIn: "()[]{}<>\"'“”‘’.,;:!?*_~#|—–…")
        var t = token.trimmingCharacters(in: edge)
        // A hyphen at an edge is a list mark or a dash, not a part of the word.
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return t.trimmingCharacters(in: edge)
    }

    /// True for a word that is written like a name in code: `espresso-api`, `k8s`,
    /// `snake_case`, `SnackBot`. A plain word and a plain hyphenated word are not.
    static func isIdentifier(_ word: String) -> Bool {
        guard let first = word.first, first.isLetter, word.filter(\.isLetter).count >= 2 else { return false }
        guard word.allSatisfy({ $0.isLetter || $0.isNumber || "-_.".contains($0) }) else { return false }
        if word.contains("_") { return true }
        if isItemId(word) { return false }
        let parts = word.split(whereSeparator: { $0 == "-" || $0 == "." }).map(String.init)
        let special = parts.contains { p in
            (p.contains(where: \.isNumber) && p.contains(where: \.isLetter)) || hasInnerCapital(p)
                || (p.count >= 2 && p.allSatisfy(\.isUppercase))
        }
        if parts.count == 1 { return special }
        // `espresso-api` is a name when a part is one: an acronym, a number in it, or a short part such as `api`.
        return special || parts.contains { techParts.contains($0.lowercased()) }
    }

    /// `A1`, `Q4`: an action item id or a quarter. Not a term.
    static func isItemId(_ word: String) -> Bool {
        guard let first = word.first, first.isLetter else { return false }
        let rest = word.dropFirst()
        return !rest.isEmpty && rest.allSatisfy(\.isNumber)
    }

    static func hasInnerCapital(_ word: String) -> Bool {
        var seenLower = false
        for ch in word {
            if ch.isLowercase { seenLower = true } else if ch.isUppercase, seenLower { return true }
        }
        // `iPhone` has the capital second. `GitHub` and `SnackBot` have a lowercase letter before it.
        return false
    }

    static func looksLikeAFile(_ word: String) -> Bool {
        guard let dot = word.lastIndex(of: "."), dot != word.startIndex else { return false }
        let ext = word[word.index(after: dot)...]
        return (1...5).contains(ext.count) && ext.allSatisfy { $0.isLetter || $0.isNumber } && ext.allSatisfy { !$0.isUppercase }
            && fileEndings.contains(String(ext))
    }

    static let fileEndings: Set<String> = [
        "json", "md", "txt", "swift", "js", "ts", "tsx", "jsx", "py", "rb", "go", "rs", "java", "kt", "c", "h", "cpp", "html",
        "css", "yml", "yaml", "toml", "sh", "png", "jpg", "jpeg", "gif", "svg", "pdf", "mp4", "mov", "wav", "csv", "xml", "lock",
        "log", "sql", "plist",
    ]

    /// Short parts that make a hyphenated word a technical name.
    static let techParts: Set<String> = [
        "api", "app", "apps", "cli", "sdk", "ui", "ux", "db", "sql", "dev", "prod", "staging", "svc", "srv", "cdn", "dns", "ci",
        "cd", "io", "js", "ts", "ml", "ai", "id", "ids", "auth", "oauth", "sso", "cron", "infra", "k8s", "http", "https", "grpc",
        "web", "ios", "mac", "macos", "v1", "v2", "v3",
    ]

    /// Words that start a sentence or an action item and are no part of a name.
    static let leadWords: Set<String> = SmartDictionary.commonWords.union([
        "add", "ask", "break", "change", "check", "close", "confirm", "correct", "create", "decide", "delete", "explain",
        "find", "fix", "follow", "investigate", "look", "move", "open", "remove", "rename", "replace", "review", "schedule",
        "send", "set", "share", "tell", "test", "update", "verify", "write", "next", "last", "first", "then", "also", "please",
        "note", "today", "tomorrow", "yesterday", "done", "left", "open", "team", "everyone", "nobody", "someone",
        "book", "call", "cancel", "deploy", "discuss", "email", "invite", "join", "keep", "merge", "order", "ping", "plan",
        "remind", "restart", "run", "ship", "show", "start", "stop", "sync", "talk", "thank", "try", "use", "wait",
        "found", "heard", "met", "said", "saw", "sent", "spoke", "told", "thanks", "per",
    ])

    /// True for a word that starts a sentence and is no name: "Fix", "Asked", "Moving".
    static func isLead(_ word: String) -> Bool {
        let w = word.lowercased()
        if leadWords.contains(w) { return true }
        for ending in ["ed", "d", "ing", "es", "s"] where w.hasSuffix(ending) && w.count - ending.count >= 3 {
            let stem = String(w.dropLast(ending.count))
            if leadWords.contains(stem) || leadWords.contains(stem + "e") { return true }
            // "planned", "shipping": the last letter is doubled.
            if stem.count >= 4, stem.last == stem.dropLast().last, leadWords.contains(String(stem.dropLast())) { return true }
        }
        return false
    }

    static let calendarWords: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march", "april",
        "may", "june", "july", "august", "september", "october", "november", "december",
    ]

    /// Capitals that are no acronym of this person's work.
    static let capsWords: Set<String> = [
        "OK", "TODO", "FYI", "ASAP", "TBD", "NA", "AM", "PM", "UTC", "GMT", "ETA", "PS", "NB", "DONE", "NOTE", "FIX", "NOT", "NO",
        "YES", "AND", "OR", "THE", "ALL", "NEW", "DO",
    ]

    /// The names of the people of a meeting, to tell a person from a thing.
    struct PeopleNames {
        private var full: [String: String] = [:]
        private var first: [String: String] = [:]

        init(_ people: [String]) {
            for name in people {
                let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
                guard !words.isEmpty, !name.contains("@") else { continue }
                full[SmartDictionary.key(name)] = name
                if words.count >= 2, words[0].count >= 3 { first[SmartDictionary.key(words[0])] = name }
            }
        }

        func has(_ phrase: String) -> Bool {
            let k = SmartDictionary.key(phrase)
            return full[k] != nil || first[k] != nil
        }

        /// The full name for a first name: `Otto` gives `Otto Lindqvist`.
        func full(_ phrase: String) -> String? {
            let k = SmartDictionary.key(phrase)
            return full[k] ?? first[k]
        }
    }
}

/// A key for how a word sounds, so that `kubectl` and `cube cuddle` meet.
///
/// Consonants go to a few classes (b and p, d and t, m and n, c and k and q,
/// s and z), vowels after the first letter are dropped, and a doubled sound counts once.
public enum Phonetic {
    public static func key(_ text: String) -> String {
        let chars = Array(SearchQuery.fold(text).filter { $0.isLetter || $0.isNumber })
        var out: [Character] = []
        var separated = true
        func push(_ c: Character) {
            if out.last == c, !separated { return }
            out.append(c)
            separated = false
        }
        let soft: Set<Character> = ["e", "i", "y"]
        var i = 0
        while i < chars.count {
            let c = chars[i]
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            switch c {
            case "a", "e", "i", "o", "u", "y":
                if i == 0 { push("A") }
                separated = true
            case "h", "w":
                break
            case "b": push("P")
            case "p":
                if next == "h" { push("F"); i += 1 } else { push("P") }
            case "f", "v": push("F")
            case "c":
                if next == "h" { push("X"); i += 1 } else if let next, soft.contains(next) { push("S") } else { push("K") }
            case "k", "q": push("K")
            case "g":
                if let next, soft.contains(next) { push("J") } else { push("K") }
            case "j": push("J")
            case "d":
                if next == "g", i + 2 < chars.count, soft.contains(chars[i + 2]) { push("J"); i += 1 } else { push("T") }
            case "t":
                push("T")
                if next == "h" { i += 1 }
            case "s":
                if next == "h" { push("X"); i += 1 } else { push("S") }
            case "z": push("S")
            case "x": push("K"); push("S")
            case "l": push("L")
            case "m", "n": push("N")
            case "r": push("R")
            default:
                if c.isNumber { push(c) }
            }
            i += 1
        }
        return String(out)
    }

    /// True when the two sound the same: equal keys of 4 sounds or more, or keys
    /// of 6 sounds or more that differ in one sound and start the same.
    public static func soundsAlike(_ a: String, _ b: String) -> Bool {
        let ka = Array(key(a)), kb = Array(key(b))
        guard ka.count >= 4, kb.count >= 4 else { return false }
        if ka == kb { return true }
        guard ka.count >= 6, kb.count >= 6, ka.first == kb.first else { return false }
        return distance(ka, kb, limit: 1) <= 1
    }

    /// The edit distance of two keys. Stops counting above `limit`.
    static func distance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        if abs(a.count - b.count) > limit { return limit + 1 }
        var row = Array(0...b.count)
        for i in 1...max(1, a.count) where i <= a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...max(1, b.count) where j <= b.count {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = current
            }
        }
        return row[b.count]
    }
}

/// Finds what the recognizer wrote for a word that an agent spelled right.
public enum SoundAlike {
    /// The words of `lines` that sound like `term` and are spelled another way:
    /// `cube cuddle` for `kubectl`. The same letters with other spaces or
    /// hyphens (`espresso API` for `espresso-api`) are not a mishearing.
    public static func heardForms(of term: String, in lines: [String], maxWords: Int = 3) -> [String] {
        let target = letters(term)
        let sounds = Phonetic.key(term).count
        guard target.count >= 4, sounds >= 3 else { return [] }
        var out: [String] = []
        for line in lines {
            let words = SearchQuery.fold(line).split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
            guard !words.isEmpty else { continue }
            // The fewest words win: `cube cuddle`, not `cube cuddle a`.
            search: for n in 1...max(1, min(maxWords, words.count)) {
                for start in 0...(words.count - n) {
                    let window = Array(words[start..<(start + n)])
                    let phrase = window.joined(separator: " ")
                    let compact = letters(phrase)
                    guard compact != target, !window.allSatisfy({ SmartDictionary.commonWords.contains($0) }) else { continue }
                    let ratio = Double(compact.count) / Double(target.count)
                    guard ratio >= 0.6, ratio <= 1.7 else { continue }
                    // A short word needs more proof: one word, nearly the same letters.
                    let short = sounds == 3 && n == 1 && target.count >= 6 && compact.count >= 6 && compact.first == target.first
                        && Phonetic.key(phrase) == Phonetic.key(term)
                        && Phonetic.distance(Array(compact), Array(target), limit: 2) <= 2
                    guard short || Phonetic.soundsAlike(term, phrase) else { continue }
                    if !out.contains(phrase) { out.append(phrase) }
                    break search
                }
            }
        }
        return Array(out.prefix(2))
    }

    static func letters(_ text: String) -> String {
        SearchQuery.fold(text).filter { $0.isLetter || $0.isNumber }
    }
}
