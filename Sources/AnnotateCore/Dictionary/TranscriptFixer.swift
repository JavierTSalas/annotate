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

    /// The replace pass: every known heard form becomes its term. The match
    /// ignores case and never cuts a longer word. The term is written as the
    /// dictionary has it. A second pass changes nothing.
    public static func apply(_ dictionary: SmartDictionary, to segments: [TranscriptSegment], by: String = "dictionary",
                             now: UTCStamp) -> Result {
        let forms = dictionary.heardForms().filter { !WordMatch.contains($0.heard, in: $0.term.text) }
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
                for r in WordMatch.ranges(of: form.heard, in: text) where !taken.contains(where: { $0.range.overlaps(r) }) {
                    taken.append((r, form.term))
                }
            }
            guard !taken.isEmpty else { continue }
            taken.sort { $0.range.lowerBound < $1.range.lowerBound }
            var fixed = "", cursor = text.startIndex
            var fixes = out[i].fixes ?? []
            for (range, term) in taken {
                fixed += text[cursor..<range.lowerBound]
                fixed += term.text
                cursor = range.upperBound
                fixes.append(TranscriptFix(from: String(text[range]), to: term.text, term: term.text, by: by, at: now))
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
