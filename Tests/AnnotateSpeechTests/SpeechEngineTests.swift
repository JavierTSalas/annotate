@testable import AnnotateCore
@testable import AnnotateSpeech
import Foundation
import XCTest

/// Which recognizer runs, and what happens when one fails. No model, no network, no audio.
final class SpeechEngineTests: XCTestCase {
    private struct Fake: SpeechRecognizing {
        var text = ""
        var error: (any Error)?
        func recognize(audioFile: URL, locale: String?, progress: ProgressHandler?) async throws -> [RecognizedPhrase] {
            if let error { throw error }
            return [RecognizedPhrase(text: text, start: 0, end: 1, tokens: [])]
        }
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func add(_ s: String) { lock.withLock { all.append(s) } }
        var list: [String] { lock.withLock { all } }
    }

    private let file = URL(fileURLWithPath: "/nowhere.caf")

    func testParakeetRunsOnlyWithItsModelAndALanguageItKnows() {
        XCTAssertEqual(AnnotateSettings().speechEngine, .parakeet)
        XCTAssertEqual(SpeechEngines.engine(.parakeet, locale: "en-US", installed: true), .parakeet)
        XCTAssertEqual(SpeechEngines.engine(.parakeet, locale: "pt_BR", installed: true), .parakeet)
        XCTAssertEqual(SpeechEngines.engine(.parakeet, locale: "en-US", installed: false), .apple)
        XCTAssertEqual(SpeechEngines.engine(.parakeet, locale: "ja-JP", installed: true), .apple)
        XCTAssertEqual(SpeechEngines.engine(.apple, locale: "en-US", installed: true), .apple, "the person chose Apple")
    }

    func testAnEmptyFolderIsNoModelAndLoadingItDownloadsNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-model-\(UUID().uuidString)")
        let model = ParakeetModel(root: root)
        XCTAssertFalse(model.isInstalled())
        XCTAssertEqual(model.bytesOnDisk(), 0)
        XCTAssertEqual(SpeechEngines.choose(.parakeet, locale: "en-US", model: model).engine, .apple)
        do {
            _ = try await ParakeetRecognizer(model: model).recognize(audioFile: file, locale: "en-US", progress: nil)
            XCTFail("a recognizer with no model must fail")
        } catch TranscriptionError.modelMissing(let name) { XCTAssertEqual(name, ParakeetModel.name) }
        // Also a direct load fails on this Mac. It does not go to the network.
        do { _ = try await ParakeetEngine.shared.manager(model.folder); XCTFail("no files, no model") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "nothing was written")
    }

    func testAModelThatDoesNotLoadGivesTheWorkToTheOther() async throws {
        let seen = Seen()
        let r = FallbackRecognizer(first: Fake(error: TranscriptionError.modelMissing("Parakeet Ultra")), second: Fake(text: "from Apple")) { seen.add("\($0)") }
        let phrases = try await r.recognize(audioFile: file, locale: nil, progress: nil)
        XCTAssertEqual(phrases.map(\.text), ["from Apple"])
        XCTAssertEqual(seen.list.count, 1)

        let fine = FallbackRecognizer(first: Fake(text: "from Parakeet"), second: Fake(text: "from Apple")) { seen.add("\($0)") }
        let first = try await fine.recognize(audioFile: file, locale: nil, progress: nil)
        XCTAssertEqual(first.map(\.text), ["from Parakeet"])
        XCTAssertEqual(seen.list.count, 1)
    }

    func testAStopOrABrokenFileIsNotTriedAgain() async {
        let seen = Seen()
        for error in [CancellationError() as any Error, TranscriptionError.unreadableAudio("broken")] {
            let r = FallbackRecognizer(first: Fake(error: error), second: Fake(text: "from Apple")) { seen.add("\($0)") }
            do { _ = try await r.recognize(audioFile: file, locale: nil, progress: nil); XCTFail("must throw") } catch {}
        }
        XCTAssertEqual(seen.list, [])
    }

    func testAnOrdinaryWordStaysAndATermGetsItsCapitals() throws {
        for word in ["react", "Swift", "meeting"] { XCTAssertTrue(EnglishWords.contains(word), word) }
        for word in ["hubspot", "kubectl", "", "two words", "re.ct"] { XCTAssertFalse(EnglishWords.contains(word), word) }

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-dictionary-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = DictionaryStore(url: file)
        try store.update { d in for t in ["ReAct", "HubSpot"] { _ = try d.add(t, by: .person, now: .now()) } }
        let transcriber = OnDeviceTranscriber(recognizer: Fake(), extractor: AVAudioExtractor(), locale: nil, progress: nil, dictionary: store)
        let line = TranscriptSegment(speaker: .me, startedAt: .now(), endedAt: .now(), offsetMs: 0, text: "The people react when hub spot is down.")
        let out = try XCTUnwrap(transcriber.corrected([line]))
        XCTAssertEqual(out.segments.first?.text, "The people react when HubSpot is down.")
        XCTAssertEqual(out.segments.first?.originalText, line.text, "the words of the recognizer stay")
    }

    func testThePiecesOfAWordStayTogether() {
        let phrases = ParakeetRecognizer.phrases(words([(" kube", 0, 0.1), ("ctl", 0.1, 0.3), (" works", 0.5, 0.8), (".", 0.8, 0.9)]))
        XCTAssertEqual(phrases.count, 1)
        XCTAssertEqual(phrases[0].text, "kubectl works.")
        XCTAssertEqual(phrases[0].tokens.map(\.text), [" kubectl", " works."])
        XCTAssertEqual(phrases[0].tokens[0].end, 0.3)
        XCTAssertTrue(ParakeetRecognizer.phrases([]).isEmpty)
    }
}
