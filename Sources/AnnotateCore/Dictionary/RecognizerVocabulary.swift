import Foundation

/// What the recognizer gets for one dictionary term: the spelling, how much it lifts, and
/// other spellings that lift as themselves.
///
/// Core has no speech framework. `ParakeetRecognizer` maps each entry to FluidAudio's
/// `CustomVocabularyTerm`, so the rules are here and the tests run on every platform.
public struct VocabularyEntry: Sendable, Equatable {
    public var text: String
    public var weight: Float
    /// Parts that the recognizer writes as they are, for example `Dana` of `Dana Ruiz`.
    /// Never a heard form: a misheard form would gain too, and the model would write it more often.
    public var aliases: [String]

    public init(text: String, weight: Float, aliases: [String] = []) {
        self.text = text
        self.weight = weight
        self.aliases = aliases
    }
}

public enum RecognizerVocabulary {
    /// The lift of a term. FluidAudio's own default, 4.5, pulled other words in
    /// ("Claude Code" became "Cloud Code"). 2 kept the gain with no harm in a test with three voices.
    public static let weight: Float = 2
    /// FluidAudio drops a surface with fewer letters.
    public static let minLetters = 3

    /// The entries for the recognizer, in the order of the terms.
    ///
    /// A person's name lifts only its rare parts, each alone: `Ruiz` of `Dana Ruiz`, not `Dana`.
    /// Measured on the Mac (8 clips, 17 Dec): with no lift Parakeet wrote "Dana" right every
    /// time and "Ruiz" as "Ruas". A lift of "Dana" or of "Dana Ruiz" made "Dana" worse in 3 of 8
    /// ("Daener", "Daina"): the lift goes to the first piece " Da" and the decoder cannot go back.
    /// A lift of "Ruiz" alone got "Dana Ruiz" right and left every "Dana" as it was. So a part
    /// that is a common first name, an ordinary word, or another term does not lift. A misheard
    /// common name is put right after recognition by its heard forms.
    ///
    /// - Parameters:
    ///   - isKnownWord: a lexicon of ordinary words. Nil keeps every part.
    ///   - isCommonName: a list of common first names. Nil keeps every part. Core has no such list:
    ///     `ParakeetRecognizer` passes the one of macOS.
    public static func entries(_ terms: [DictionaryTerm], isKnownWord: ((String) -> Bool)? = nil,
                               isCommonName: ((String) -> Bool)? = nil) -> [VocabularyEntry] {
        var taken = Set<String>()
        var out: [VocabularyEntry] = []
        func add(_ text: String) {
            guard letters(text) >= minLetters, taken.insert(SmartDictionary.key(text)).inserted else { return }
            out.append(VocabularyEntry(text: text, weight: weight))
        }
        // A term of kind "other" with a common first name in it is a name too: `annotate dictionary add`
        // saves "other" when no kind is given, and the Mac test of "Dana Ruiz" as "other" failed the same way.
        func isName(_ t: DictionaryTerm) -> Bool {
            if t.kind == .person { return true }
            guard t.kind == .other, let isCommonName else { return false }
            return words(t.text).contains { $0.first?.isUppercase == true && isCommonName($0) }
        }
        for term in terms where !isName(term) { add(term.text) }
        for term in terms where isName(term) {
            for part in words(term.text) {
                let clean = part.trimmingCharacters(in: .punctuationCharacters)
                guard clean.first?.isUppercase == true, isKnownWord?(clean) != true, isCommonName?(clean) != true else { continue }
                add(clean)
            }
        }
        return out
    }

    private static func words(_ s: String) -> [String] { s.split(whereSeparator: { $0.isWhitespace }).map(String.init) }

    private static func letters(_ s: String) -> Int { s.filter { !$0.isWhitespace }.count }
}
