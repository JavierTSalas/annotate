import XCTest
@testable import AnnotateCore

/// What the speech recognizer gets from the dictionary, and what it teaches back.
final class RecognizerVocabularyTests: XCTestCase {
    private let t0 = UTCStamp("2026-12-17T05:00:00.000Z")!
    private let common: Set<String> = ["will", "mark", "the", "code"]

    private func term(_ text: String, _ kind: DictionaryTerm.Kind) -> DictionaryTerm {
        DictionaryTerm(text: text, kind: kind, firstSeen: t0)
    }

    func testANameLiftsMoreAndItsPartsLiftAlone() {
        let entries = RecognizerVocabulary.entries([term("Dana Ruiz", .person), term("kubectl", .code)],
                                                   isKnownWord: { self.common.contains($0.lowercased()) })
        XCTAssertEqual(entries.map(\.text), ["Dana Ruiz", "kubectl"])
        XCTAssertEqual(entries[0].weight, RecognizerVocabulary.personWeight)
        XCTAssertEqual(entries[0].aliases, ["Dana", "Ruiz"], "People say a first name more often than a whole name")
        XCTAssertEqual(entries[1].weight, RecognizerVocabulary.weight)
        XCTAssertEqual(entries[1].aliases, [])
        XCTAssertLessThan(RecognizerVocabulary.personWeight, 4.5, "Below FluidAudio's default, which pulled other words in")
    }

    func testAPartThatIsAnOrdinaryWordOrAnotherTermDoesNotLift() {
        let entries = RecognizerVocabulary.entries([term("Will Mark", .person), term("Dana", .person), term("Dana Ruiz", .person),
                                                    term("Al Ng", .person)],
                                                   isKnownWord: { self.common.contains($0.lowercased()) })
        XCTAssertEqual(entries[0].aliases, [], "will and mark are ordinary words: the lift ignores case")
        XCTAssertEqual(entries[1].aliases, [], "A one-word name is its own text")
        XCTAssertEqual(entries[2].aliases, ["Ruiz"], "Dana is a term of its own")
        XCTAssertTrue(entries.allSatisfy { !$0.aliases.contains("Al") }, "Too short for the recognizer")
    }

    func testHeardFormsNeverLift() {
        var t = term("Dana", .person)
        t.soundsLike = ["ainer"]
        let entry = RecognizerVocabulary.entries([t])[0]
        XCTAssertFalse(([entry.text] + entry.aliases).contains { $0.lowercased() == "ainer" })
    }

    func testTooShortTermsAreLeftOut() {
        XCTAssertEqual(RecognizerVocabulary.entries([term("Al", .person), term("Q3", .other), term("Zed", .other)]).map(\.text), ["Zed"])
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
