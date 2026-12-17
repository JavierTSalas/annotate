import Foundation

/// The list of common first names that comes with macOS, for one question: does the
/// recognizer know this name already? Such a name gets no lift (see `RecognizerVocabulary`).
public enum CommonNames {
    /// One name on each line. Mapped, so that it takes no memory of its own.
    private static let list = (try? Data(contentsOf: URL(fileURLWithPath: "/usr/share/dict/propernames"), options: .alwaysMapped)) ?? Data()

    /// False for any name on a Mac with no list.
    public static func contains(_ name: String) -> Bool {
        guard let first = name.first, name.count >= 2, name.allSatisfy({ $0.isASCII && $0.isLetter }) else { return false }
        let cased = first.uppercased() + name.dropFirst().lowercased()
        return list.range(of: Data("\n\(cased)\n".utf8)) != nil || list.starts(with: Data("\(cased)\n".utf8))
    }
}
