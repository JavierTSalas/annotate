import AnnotateCore
import Foundation
import Observation

/// The living list of words: what it holds, what is new, and what an agent changed.
@MainActor
@Observable
final class DictionaryModel {
    /// Suggested words that wait for the person. The sidebar shows the number.
    private(set) var newCount = 0
}
