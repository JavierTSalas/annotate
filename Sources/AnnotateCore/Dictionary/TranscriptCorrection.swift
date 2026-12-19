import Foundation

/// One correction of a transcript, by a person or an agent: the words change
/// in one place, the original stays in the file, and the dictionary learns the pair.
public enum TranscriptCorrection {
    public struct Outcome: Sendable {
        /// The line, counted from 1.
        public var line: Int
        public var fix: TranscriptFix
        /// The line as it reads now.
        public var text: String
        /// The dictionary term that the correction made or used.
        public var term: DictionaryTerm?
        /// Why the dictionary did not take the word. The line is fixed all the same.
        public var refusal: DictionaryFailure?
    }

    /// Fixes the first place of `from` in one line of the session and saves the transcript.
    ///
    /// - Parameters:
    ///   - line: the line number from 1. Nil: the line that has `from`, nearest to `at` when given.
    ///   - term: the dictionary term. Nil: `to`, when it has at most four words. A rewrite of a sentence teaches no word.
    ///   - store: the dictionary. Nil: only the transcript changes.
    ///   - isKnownWord: a lexicon. Ordinary speech ("row" for "Rho", "any sort" for "Answered") and an
    ///     acronym ("ICPs") are fixed in their place and are not learned as a heard form, because a
    ///     replace everywhere would change correct text.
    ///   - teach: false fixes the line and leaves the dictionary as it is.
    public static func apply(_ s: AgentSession, from: String, to: String, line: Int? = nil, at: UTCStamp? = nil,
                             term: String? = nil, kind: DictionaryTerm.Kind? = nil, by actor: DictionaryActor,
                             store: DictionaryStore?, isKnownWord: ((String) -> Bool)? = nil, teach: Bool = true,
                             now: UTCStamp = .now()) throws -> Outcome {
        var segments = s.transcript
        let index = try TranscriptFixer.lineIndex(in: segments, line: line, at: at, containing: from)
        let given = term.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let termText = given ?? (to.split(whereSeparator: \.isWhitespace).count <= 4 ? to : nil)
        let fix = try TranscriptFixer.correct(&segments, at: index, from: from, to: to, term: termText, by: actor.name, now: now)
        try SessionStore.attachTranscript(segments, folder: s.folder)
        var out = Outcome(line: index + 1, fix: fix, text: segments[index].text)
        guard teach, let store, let termText else { return out }

        let proof = DictionaryTerm.Evidence(session: s.manifest.id, at: segments[index].startedAt, note: "transcript line \(index + 1)")
        let demo = s.manifest.demo == true
        // The heard form is a part of the term when `to` holds more than the term.
        let ordinary = SmartDictionary.isOrdinarySpeech(fix.from, isKnownWord: isKnownWord) || SmartDictionary.isAcronym(fix.from)
        let heard = SmartDictionary.key(termText) == SmartDictionary.key(to) && !ordinary ? [fix.from] : []
        do {
            out.term = try store.update { d -> DictionaryTerm in
                let t: DictionaryTerm
                do {
                    t = try d.add(termText, kind: kind, soundsLike: heard, evidence: proof, by: actor, demo: demo, now: now)
                } catch DictionaryFailure.unsafeHeardForm {
                    // The place is fixed. The words are too common to replace everywhere.
                    t = try d.add(termText, kind: kind, evidence: proof, by: actor, demo: demo, now: now)
                }
                d.markUsed(t.text, now: now)
                d.recordCorrection(from: fix.from, to: fix.to, term: t.text, by: actor, session: s.manifest.id, now: now)
                return d.term(t.text) ?? t
            }
        } catch let failure as DictionaryFailure {
            out.refusal = failure
        }
        return out
    }
}
