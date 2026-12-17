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
    /// The lift of a person's name. A name is rare in the model's training text ("Dana" came out
    /// as "Ainer"), so it lifts more. Still below FluidAudio's default.
    public static let personWeight: Float = 3
    /// FluidAudio drops a surface with fewer letters.
    public static let minLetters = 3

    /// The entries for the recognizer, in the order of the terms.
    ///
    /// A person's name with more than one word also lifts each part alone (`Dana` of `Dana Ruiz`),
    /// because people say a first name more often than a whole name. A part that is an ordinary
    /// word (`Will`, `Mark`) or another term is left out: the lift ignores case, so it would
    /// pull the ordinary word too.
    ///
    /// - Parameter isKnownWord: a lexicon of ordinary words. Nil keeps every part.
    public static func entries(_ terms: [DictionaryTerm], isKnownWord: ((String) -> Bool)? = nil) -> [VocabularyEntry] {
        var taken = Set(terms.map(\.id))
        var out: [VocabularyEntry] = []
        for term in terms {
            guard letters(term.text) >= minLetters else { continue }
            var aliases: [String] = []
            if term.kind == .person {
                for part in term.text.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
                    let clean = part.trimmingCharacters(in: .punctuationCharacters)
                    guard letters(clean) >= minLetters, clean.first?.isUppercase == true,
                          isKnownWord?(clean) != true, taken.insert(SmartDictionary.key(clean)).inserted else { continue }
                    aliases.append(clean)
                }
            }
            out.append(VocabularyEntry(text: term.text, weight: term.kind == .person ? personWeight : weight, aliases: aliases))
        }
        return out
    }

    private static func letters(_ s: String) -> Int { s.filter { !$0.isWhitespace }.count }
}
