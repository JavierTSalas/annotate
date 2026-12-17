import XCTest
@testable import AnnotateCore

/// What the speech recognizer gets from the dictionary, and what it teaches back.
final class RecognizerVocabularyTests: XCTestCase {
    private let t0 = UTCStamp("2026-12-17T05:00:00.000Z")!
    private let common: Set<String> = ["will", "mark", "the", "code"]

    private func term(_ text: String, _ kind: DictionaryTerm.Kind) -> DictionaryTerm {
        DictionaryTerm(text: text, kind: kind, firstSeen: t0)
    }

    private let names: Set<String> = ["dana", "priya"]

    private func entries(_ terms: [DictionaryTerm]) -> [VocabularyEntry] {
        RecognizerVocabulary.entries(terms, isKnownWord: { self.common.contains($0.lowercased()) },
                                     isCommonName: { self.names.contains($0.lowercased()) })
    }

    func testANameLiftsOnlyItsRareParts() {
        // Measured on the Mac: a lift of "Dana" or "Dana Ruiz" turned "Dana" into "Daener";
        // a lift of "Ruiz" alone got "Dana Ruiz" right.
        let out = entries([term("Dana Ruiz", .person), term("kubectl", .code)])
        XCTAssertEqual(out.map(\.text), ["kubectl", "Ruiz"])
        XCTAssertTrue(out.allSatisfy { $0.weight == RecognizerVocabulary.weight && $0.aliases.isEmpty })
        XCTAssertLessThan(RecognizerVocabulary.weight, 4.5, "Below FluidAudio's default, which pulled other words in")
    }

    func testACommonNameAnOrdinaryWordOrAnotherTermDoesNotLift() {
        let out = entries([term("Dana", .person), term("Will Mark", .person), term("Priya Ramaswamy", .person),
                           term("Ramaswamy", .product), term("Al Ng", .person)])
        XCTAssertEqual(out.map(\.text), ["Ramaswamy"], "Each surface lifts once; common names, words and short parts not at all")
    }

    func testATermOfKindOtherWithACommonFirstNameIsAName() {
        // `annotate dictionary add "Dana Ruiz"` saves kind other. On the Mac it lifted whole and made "Daener".
        XCTAssertEqual(entries([term("Dana Ruiz", .other), term("Dana", .other), term("OpenRouter", .other),
                                term("Dana Ruiz Ltd", .product)]).map(\.text),
                       ["OpenRouter", "Dana Ruiz Ltd", "Ruiz"])
        XCTAssertEqual(RecognizerVocabulary.entries([term("Dana Ruiz", .other)]).map(\.text), ["Dana Ruiz"],
                       "With no list of names, a term of kind other lifts as it is")
    }

    func testHeardFormsNeverLift() {
        var t = term("Dana Ruiz", .person)
        t.soundsLike = ["ainer", "ruas"]
        XCTAssertFalse(entries([t]).contains { ["ainer", "ruas"].contains($0.text.lowercased()) })
    }

    func testTooShortTermsAreLeftOut() {
        XCTAssertEqual(RecognizerVocabulary.entries([term("Al", .other), term("Q3", .other), term("Zed", .other)]).map(\.text), ["Zed"])
    }

    // MARK: Unsure words

    func testAnUnsureNameLikeWordIsACandidateThenASuggestion() throws {
        let lines = ["Then we push it with Kubectl and ship.", "the code is fine"]
        let found = DictionaryLearner.spokenObservations(lines: lines, unsure: ["kubectl", "code"], session: "s1", people: [],
                                                         isKnownWord: { self.common.contains($0.lowercased()) })
        XCTAssertEqual(found.map(\.text), ["Kubectl"], "An ordinary word that was unsure is no name")
        XCTAssertEqual(found.first?.source, .spoken)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-vocab-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DictionaryStore(url: folder.appendingPathComponent("dictionary.json"))
        XCTAssertTrue(try DictionaryLearner.learnFromSpeech(lines: lines, unsure: ["kubectl"], session: "s1", in: store, now: t0).isEmpty,
                      "One session is a candidate")
        let second = try DictionaryLearner.learnFromSpeech(lines: lines, unsure: ["kubectl"], session: "s2", in: store, now: t0)
        XCTAssertEqual(second.map(\.state), [.suggested], "A second session makes it a suggestion, never active")
    }

    func testSureWordsAndPeopleAndTheDemoTeachNothing() throws {
        let lines = ["Ask Priya Shah about Rummage."]
        XCTAssertTrue(DictionaryLearner.spokenObservations(lines: lines, unsure: [], session: "s", people: [], isKnownWord: nil).isEmpty)
        let found = DictionaryLearner.spokenObservations(lines: lines, unsure: ["priya", "shah"], session: "s", people: ["Priya Shah"],
                                                         isKnownWord: nil)
        XCTAssertTrue(found.isEmpty, "The people of the meeting come in as people already")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-vocab-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DictionaryStore(url: folder.appendingPathComponent("dictionary.json"))
        XCTAssertTrue(try DictionaryLearner.learnFromSpeech(lines: lines, unsure: ["rummage"], session: "s", demo: true, in: store).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
    }
}
