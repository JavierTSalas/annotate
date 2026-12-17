@testable import AnnotateCore
@testable import AnnotateSpeech
import Foundation
import XCTest

/// What Parakeet gets from the dictionary, and the unsure words it gives back. No model, no audio.
final class SpeechVocabularyTests: XCTestCase {
    private let t0 = UTCStamp("2026-12-17T05:00:00.000Z")!

    func testANameLiftsOnlyItsRarePart() throws {
        try XCTSkipUnless(CommonNames.contains("Dana"), "This Mac has no list of first names")
        var dana = DictionaryTerm(text: "Dana Ruiz", kind: .person, firstSeen: t0)
        dana.soundsLike = ["ainer"]
        let terms = ParakeetRecognizer.customTerms([dana, DictionaryTerm(text: "kubectl", kind: .code, firstSeen: t0)])
        XCTAssertEqual(terms.map(\.text), ["kubectl", "Ruiz"], "A lift of Dana made it Daener on the Mac")
        XCTAssertTrue(terms.allSatisfy { $0.weight == RecognizerVocabulary.weight && $0.aliases == nil })
    }

    func testCommonNames() {
        XCTAssertFalse(CommonNames.contains("Ruiz"))
        XCTAssertFalse(CommonNames.contains(""))
        XCTAssertFalse(CommonNames.contains("Dana Ruiz"))
    }

    func testAWordIsAsSureAsItsLeastSurePiece() {
        let phrases = ParakeetRecognizer.phrases([
            RecognizedToken(text: " Ai", start: 0, end: 0.1, confidence: 0.9),
            RecognizedToken(text: "ner", start: 0.1, end: 0.3, confidence: 0.3),
            RecognizedToken(text: " said", start: 0.4, end: 0.6, confidence: 0.95),
        ])
        XCTAssertEqual(phrases[0].tokens.map(\.confidence), [0.3, 0.95])
        XCTAssertEqual(OnDeviceTranscriber.unsureWords(phrases), ["ainer"])
    }

    func testTokensWithNoConfidenceAreNotUnsure() {
        let phrase = RecognizedPhrase(text: "Hello", start: 0, end: 1, tokens: [RecognizedToken(text: "Hello", start: 0, end: 1)])
        XCTAssertTrue(OnDeviceTranscriber.unsureWords([phrase]).isEmpty)
    }

    func testAnOldTokenFileStillReads() throws {
        let token = try JSONDecoder().decode(RecognizedToken.self, from: Data(#"{"text":"hi","start":0,"end":1}"#.utf8))
        XCTAssertNil(token.confidence)
    }
}
