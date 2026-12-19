import Foundation

/// Corrects transcript text and keeps what the recognizer wrote, so that every
/// fix shows and can be undone.
///
/// Two ways in: the replace pass puts the dictionary term where a known heard
/// form stands, and a person or an agent fixes one place.
public enum TranscriptFixer {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case noLine(String)
        case notInLine(from: String, line: Int, text: String)
        case manyLines(from: String, lines: [Int])
        case nothingToChange

        public var description: String {
            switch self {
            case .noLine(let why): return "No such transcript line. \(why)"
            case .notInLine(let from, let line, let text):
                return "Line \(line) does not have \"\(from)\". It reads: \(text)"
            case .manyLines(let from, let lines):
                return "\"\(from)\" is in lines \(lines.map(String.init).joined(separator: ", ")). Pass line, or a time."
            case .nothingToChange: return "from and to are the same."
            }
        }
    }

    public struct Result: Sendable, Equatable {
        public var segments: [TranscriptSegment]
        /// How many places changed.
        public var fixes: Int
        /// How often each term was used, by its text.
        public var used: [String: Int]
    }

    /// One way of writing that the replace pass looks for, and the term that was meant.
    struct Form {
        var regex: NSRegularExpression
        var term: DictionaryTerm
        /// The length of the written form. The longest form goes first.
        var length: Int
        var key: String
        /// True for a heard form of the term, false for the term written another way.
        var heard = false
    }

    /// What the replace pass looks for, the longest form first, so that
    /// `cube cuddle rollout` wins over `cube cuddle`.
    ///
    /// A heard form of ordinary speech (`slot`, `any sort`) is left out, unless the person pinned or
    /// typed the term: a replace everywhere would change what was said right. Such forms can be in
    /// `dictionary.json` from before the rule.
    static func forms(of dictionary: SmartDictionary, isKnownWord: (@Sendable (String) -> Bool)?) -> [Form] {
        var list: [Form] = []
        for entry in dictionary.heardForms() where !WordMatch.contains(entry.heard, in: entry.term.text) {
            if !entry.term.isProtected, SmartDictionary.isOrdinarySpeech(entry.heard, isKnownWord: isKnownWord) { continue }
            guard let regex = WordMatch.regex(of: entry.heard) else { continue }
            list.append(Form(regex: regex, term: entry.term, length: entry.heard.count, key: entry.heard, heard: true))
        }
        for term in dictionary.terms where term.state == .active {
            guard let written = InnerCapitals.written(term.text, isKnownWord: isKnownWord) else { continue }
            list.append(Form(regex: written.regex, term: term, length: written.length, key: term.text))
        }
        list.sort { (a: Form, b: Form) -> Bool in
            if a.length != b.length { return a.length > b.length }
            return a.key < b.key
        }
        return list
    }

    /// The replace pass. It writes the term as the dictionary has it in two cases:
    /// - a known heard form stands there (`cube cuddle` → `kubectl`);
    /// - the term has a capital inside it, and the recognizer wrote its parts
    ///   apart or in another case (`hub spot`, `hubspot` → `HubSpot`).
    ///
    /// The match ignores case and never cuts a longer word. Each fix keeps the
    /// words of the recognizer. A second pass changes nothing.
    ///
    /// - Parameter isKnownWord: a lexicon, for example the spelling checker of macOS.
    ///   With it, an ordinary word is not rewritten to a term that differs only in
    ///   its capitals (`react` stays, also when `ReAct` is a term).
    public static func apply(_ dictionary: SmartDictionary, to segments: [TranscriptSegment], by: String = "dictionary",
                             isKnownWord: (@Sendable (String) -> Bool)? = nil, now: UTCStamp) -> Result {
        let forms = Self.forms(of: dictionary, isKnownWord: isKnownWord)
        var out = segments
        var count = 0
        var used: [String: Int] = [:]
        guard !forms.isEmpty else { return Result(segments: out, fixes: 0, used: [:]) }
        for i in out.indices {
            let text = out[i].text
            // All matches on the text as it is, the longest form first, with no overlap:
            // a replaced place is never matched again.
            var taken: [(range: Range<String.Index>, term: DictionaryTerm)] = []
            for form in forms {
                for r in WordMatch.ranges(of: form.regex, in: text) where !taken.contains(where: { $0.range.overlaps(r) }) {
                    // An acronym that the recognizer wrote in capitals (`ICPs`) is a real word, not a mishearing.
                    if form.heard, SmartDictionary.isAcronym(String(text[r])) { continue }
                    taken.append((r, form.term))
                }
            }
            // A place that has the term as the dictionary writes it is right. It stays, and no form cuts into it.
            guard taken.contains(where: { text[$0.range] != $0.term.text }) else { continue }
            taken.sort { $0.range.lowerBound < $1.range.lowerBound }
            var fixed = "", cursor = text.startIndex
            var fixes = out[i].fixes ?? []
            for (range, term) in taken {
                let wrote = String(text[range])
                fixed += text[cursor..<range.lowerBound]
                cursor = range.upperBound
                guard wrote != term.text else { fixed += wrote; continue }
                fixed += term.text
                fixes.append(TranscriptFix(from: wrote, to: term.text, term: term.text, by: by, at: now))
                used[term.text, default: 0] += 1
                count += 1
            }
            fixed += text[cursor...]
            if out[i].originalText == nil { out[i].originalText = text }
            out[i].text = fixed
            out[i].fixes = fixes
        }
        return Result(segments: out, fixes: count, used: used)
    }

    /// The line of a correction, from 0: by its number (from 1), else by the
    /// time and the words, else the only line that has the words.
    public static func lineIndex(in segments: [TranscriptSegment], line: Int?, at: UTCStamp?, containing from: String) throws -> Int {
        if let line {
            guard line >= 1, line <= segments.count else {
                throw Failure.noLine("The transcript has \(segments.count) lines. Lines count from 1.")
            }
            return line - 1
        }
        let having = segments.indices.filter { !WordMatch.ranges(of: from, in: segments[$0].text).isEmpty }
        if let at {
            func gap(_ s: TranscriptSegment) -> Int64 {
                if at < s.startedAt { return s.startedAt.milliseconds(since: at) }
                if at > s.endedAt { return at.milliseconds(since: s.endedAt) }
                return 0
            }
            if let near = having.min(by: { gap(segments[$0]) < gap(segments[$1]) }), gap(segments[near]) <= 60_000 { return near }
            throw Failure.noLine("No line within 60 s of that time has \"\(from)\".")
        }
        if having.count == 1 { return having[0] }
        if having.isEmpty { throw Failure.noLine("No line has \"\(from)\". Read the transcript again: the words may be fixed already.") }
        throw Failure.manyLines(from: from, lines: having.map { $0 + 1 })
    }

    /// Fixes the first place of `from` in one line.
    @discardableResult
    public static func correct(_ segments: inout [TranscriptSegment], at index: Int, from: String, to: String, term: String? = nil,
                               by: String?, now: UTCStamp) throws -> TranscriptFix {
        let meant = to.trimmingCharacters(in: .whitespacesAndNewlines)
        let heard = from.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !meant.isEmpty, !heard.isEmpty, heard != meant else { throw Failure.nothingToChange }
        guard segments.indices.contains(index) else { throw Failure.noLine("The transcript has \(segments.count) lines.") }
        let text = segments[index].text
        guard let range = WordMatch.ranges(of: heard, in: text).first else {
            throw Failure.notInLine(from: heard, line: index + 1, text: text)
        }
        let fix = TranscriptFix(from: String(text[range]), to: meant, term: term, by: by, at: now)
        if segments[index].originalText == nil { segments[index].originalText = text }
        segments[index].text = text.replacingCharacters(in: range, with: meant)
        segments[index].fixes = (segments[index].fixes ?? []) + [fix]
        return fix
    }

    /// Puts a line back as the recognizer wrote it. Returns the fixes that went away.
    @discardableResult
    public static func undo(_ segments: inout [TranscriptSegment], at index: Int) -> [TranscriptFix] {
        guard segments.indices.contains(index), let original = segments[index].originalText else { return [] }
        let gone = segments[index].fixes ?? []
        segments[index].text = original
        segments[index].originalText = nil
        segments[index].fixes = nil
        return gone
    }

    /// `(fixed: cube cuddle → kubectl)` for a line with fixes, else nothing.
    public static func mark(_ segment: TranscriptSegment) -> String {
        guard let fixes = segment.fixes, !fixes.isEmpty else { return "" }
        return " (fixed: " + fixes.map { "\($0.from) → \($0.to)" }.joined(separator: ", ") + ")"
    }

    /// The line that every transcript reader gets: the words come from a machine.
    public static let caution = "The transcript is machine-made. It can mishear names and technical words. "
        + "Where the words and a screenshot differ, trust the screenshot."
}

/// A term with a capital inside it, such as `HubSpot`, `SwiftUI` or `NSHostingView`.
///
/// A recognizer writes such a name as it hears it: `hub spot`, `Swift UI`,
/// `NS hosting view`, or in one piece with other capitals, `Hubspot`.
public enum InnerCapitals {
    /// The parts of one word: `NSHostingView` → `NS`, `Hosting`, `View`.
    /// One part: the word has no capital inside, or it is not letters and digits only.
    public static func parts(_ word: String) -> [String] {
        let chars = Array(word)
        guard chars.allSatisfy({ $0.isLetter || $0.isNumber }) else { return [word] }
        var parts: [String] = []
        var current = ""
        for (i, c) in chars.enumerated() {
            if i > 0, c.isUppercase, !current.isEmpty {
                let before = chars[i - 1]
                // `HubSpot`: a capital after a small letter or a digit starts a part.
                var starts = before.isLowercase || before.isNumber
                // `NSHosting`: the last capital of a run starts a part when two small letters follow.
                // The `s` of `APIs` does not.
                if !starts, before.isUppercase, i + 2 < chars.count, chars[i + 1].isLowercase, chars[i + 2].isLowercase {
                    starts = true
                }
                if starts { parts.append(current); current = "" }
            }
            current.append(c)
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    /// True when a space between the parts is safe to match: `hub spot`, not `linked in` or `we work`.
    static func safeApart(_ parts: [String]) -> Bool {
        parts.count > 1 && parts.allSatisfy { $0.count >= 2 && !SmartDictionary.commonWords.contains($0.lowercased()) }
    }

    /// `hub spot` for `HubSpot`: the term as a recognizer writes it when it hears the parts.
    /// Nil when the term has no capital inside, or when its parts are common words.
    public static func apart(_ term: String) -> String? {
        var any = false
        let words: [String] = term.split(whereSeparator: \.isWhitespace).map { (word: Substring) -> String in
            let p = parts(String(word))
            guard safeApart(p) else { return word.lowercased() }
            any = true
            return p.joined(separator: " ").lowercased()
        }
        return any ? words.joined(separator: " ") : nil
    }

    /// The pattern that finds the term in any case, with its parts together or apart.
    /// Nil when the term has no capital inside.
    static func written(_ term: String, isKnownWord: (@Sendable (String) -> Bool)? = nil) -> (regex: NSRegularExpression, length: Int)? {
        let words: [String] = term.split(whereSeparator: \.isWhitespace).map(String.init)
        var any = false
        var patterns: [String] = []
        var length = max(0, words.count - 1)
        for word in words {
            let p = parts(word)
            if p.count > 1 { any = true }
            if safeApart(p) {
                patterns.append(p.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "[\\s\\-]?"))
                length += word.count + p.count - 1
            } else {
                patterns.append(NSRegularExpression.escapedPattern(for: word))
                length += word.count
            }
        }
        guard any else { return nil }
        if words.count == 1 {
            // A term that is an ordinary word in small letters (`react` for `ReAct`) is not matched
            // in one piece: "we react" must stay. Its parts with a space between them are still a match.
            let small = term.lowercased()
            if TermExtractor.leadWords.contains(small) || (isKnownWord?(small) ?? false) {
                let p = parts(term)
                guard safeApart(p) else { return nil }
                patterns = [p.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "[\\s\\-]")]
            }
        }
        let pattern = "(?<![\\p{L}\\p{N}])" + patterns.joined(separator: "\\s+") + "(?![\\p{L}\\p{N}])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        return (regex, length)
    }
}
