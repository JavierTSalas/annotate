import Foundation

/// The word list that comes with macOS, for one question: is this an ordinary word?
/// The replace pass then leaves "react" alone when the dictionary has "ReAct".
public enum EnglishWords {
    /// One word on each line. Mapped, so that it takes no memory of its own.
    private static let list = (try? Data(contentsOf: URL(fileURLWithPath: "/usr/share/dict/words"), options: .alwaysMapped)) ?? Data()

    /// False for a name, a term, and any word on a Mac with no list.
    public static func contains(_ word: String) -> Bool {
        let w = word.lowercased()
        guard !w.isEmpty, w.allSatisfy({ $0.isASCII && $0.isLetter }) else { return false }
        return list.range(of: Data("\n\(w)\n".utf8)) != nil
    }
}
