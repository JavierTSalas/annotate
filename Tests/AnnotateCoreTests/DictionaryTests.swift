import XCTest
@testable import AnnotateCore

/// The smart dictionary: the rules, the word finder, the sound-alike match and the store.
final class DictionaryTests: XCTestCase {
    private let t0 = UTCStamp("2026-12-17T05:00:00.000Z")!
    private func day(_ n: Int) -> UTCStamp { t0.advanced(byMilliseconds: Int64(n) * 86_400_000) }

    // MARK: Rules

    func testAPersonAddsAndTheTermIsActiveAndProtected() throws {
        var d = SmartDictionary()
        let t = try d.add("  `kubectl` ", kind: .code, soundsLike: ["Cube  Cuddle"], by: .person, now: t0)
        XCTAssertEqual(t.text, "kubectl")
        XCTAssertEqual(t.soundsLike, ["cube cuddle"])
        XCTAssertEqual(t.state, .active)
        XCTAssertEqual(t.addedBy, "me")
        XCTAssertTrue(t.isProtected)
        XCTAssertEqual(t.sources, [.init(source: .user, count: 1)])
        XCTAssertTrue(d.changes.isEmpty, "The change list is for agents")

        // The same word again, in another case, is the same term.
        try d.add("Kubectl", by: .person, now: day(1))
        XCTAssertEqual(d.terms.count, 1)
        XCTAssertEqual(d.terms[0].text, "Kubectl")
        XCTAssertEqual(d.terms[0].lastSeen, day(1))

        XCTAssertThrowsError(try d.add(" … ", by: .person, now: t0)) { XCTAssertEqual($0 as? DictionaryFailure, .empty) }
        XCTAssertThrowsError(try d.add(String(repeating: "x", count: 81), by: .person, now: t0))
    }

    func testHeardFormsMustBeSafeToReplace() throws {
        var d = SmartDictionary()
        try d.add("Rummage", by: .person, now: t0)
        for bad in ["the", "it is", "ok", "rummage", "Rummage", "  "] {
            XCTAssertThrowsError(try d.add("kubectl", soundsLike: [bad], by: .agent("codex"), now: t0), bad) {
                guard case .unsafeHeardForm = $0 as? DictionaryFailure else { return XCTFail("\($0)") }
            }
        }
        XCTAssertNil(d.term("kubectl"), "A refused add stores nothing")
        // Another term of the dictionary cannot be a heard form.
        XCTAssertThrowsError(try d.add("Rampage", soundsLike: ["rummage"], by: .person, now: t0))
        XCTAssertNoThrow(try d.add("kubectl", soundsLike: ["cube cuddle", "cube control"], by: .agent("codex"), now: t0))
    }

    func testAgentLimits() throws {
        var d = SmartDictionary()
        try d.add("Rummage", kind: .product, by: .person, now: t0)
        try d.add("Prospector", by: .agent("claude-code"), now: t0)
        var pin = SmartDictionary.TermUpdate()
        pin.pinned = true
        try d.update("Prospector", pin, by: .person, now: t0)
        let agent = DictionaryActor.agent("claude-code")

        // A heard form is welcome on a protected term. Nothing else is.
        var heard = SmartDictionary.TermUpdate()
        heard.addSoundsLike = ["rummidge"]
        XCTAssertEqual(try d.update("rummage", heard, by: agent, now: day(1)).soundsLike, ["rummidge"])
        var rename = SmartDictionary.TermUpdate()
        rename.rename = "Rummage Labs"
        var ignore = SmartDictionary.TermUpdate()
        ignore.state = .ignored
        var kind = SmartDictionary.TermUpdate()
        kind.kind = .person
        for (name, u) in [("rename", rename), ("ignore", ignore), ("kind", kind)] {
            for term in ["Rummage", "Prospector"] {
                XCTAssertThrowsError(try d.update(term, u, by: agent, now: day(1)), "\(name) \(term)") {
                    XCTAssertEqual($0 as? DictionaryFailure, .protected(term))
                }
            }
        }
        XCTAssertThrowsError(try d.update("Rummage", pin, by: agent, now: day(1))) {
            guard case .personOnly = $0 as? DictionaryFailure else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try d.remove("Rummage", by: agent))
        XCTAssertThrowsError(try d.update("Nothing", heard, by: agent, now: t0)) {
            XCTAssertEqual($0 as? DictionaryFailure, .noTerm("Nothing"))
        }

        // What the person ignored stays ignored for an agent, by add, by update and by what it writes.
        try d.add("Cofee", by: .agent("codex"), now: t0)
        try d.update("Cofee", ignore, by: .person, now: day(1))
        XCTAssertThrowsError(try d.add("cofee", by: agent, now: day(2))) {
            XCTAssertEqual($0 as? DictionaryFailure, .ignoredByPerson("Cofee"))
        }
        var activate = SmartDictionary.TermUpdate()
        activate.state = .active
        XCTAssertThrowsError(try d.update("Cofee", activate, by: agent, now: day(2)))
        XCTAssertNil(d.observe(.init(text: "Cofee", source: .agent, session: "s1"), now: day(2)))
        XCTAssertEqual(d.term("Cofee")?.state, .ignored)
        // The person can bring it back.
        XCTAssertEqual(try d.add("Cofee", by: .person, now: day(3)).state, .active)

        // An agent can ignore its own term, and bring back what an agent ignored.
        try d.add("espresso-api", by: agent, now: t0)
        XCTAssertEqual(try d.update("espresso-api", ignore, by: .agent("codex"), now: day(1)).ignoredBy, "codex")
        XCTAssertEqual(try d.update("espresso-api", activate, by: agent, now: day(2)).state, .active)
        XCTAssertNil(d.term("espresso-api")?.ignoredBy)
    }

    func testAgentChangesAreListedAndCanBeUndone() throws {
        var d = SmartDictionary()
        let agent = DictionaryActor.agent("claude-code")
        try d.add("kubectl", kind: .code, evidence: .init(session: "s1", moment: "m3"), by: agent, now: t0)
        XCTAssertEqual(d.changes.map(\.id), ["C1"])
        XCTAssertEqual(d.changes[0].action, .added)
        XCTAssertEqual(d.term("kubectl")?.evidence, [.init(session: "s1", moment: "m3", by: "claude-code")])

        var u = SmartDictionary.TermUpdate()
        u.addSoundsLike = ["cube cuddle"]
        u.rename = "Kubectl CLI"
        try d.update("kubectl", u, by: agent, now: day(1))
        XCTAssertEqual(d.agentChanges.map(\.id), ["C2", "C1"])
        XCTAssertEqual(d.changes[1].before?.text, "kubectl")

        // Undo the rename: the term of before is back.
        try d.undo(change: "c2")
        XCTAssertEqual(d.terms.map(\.text), ["kubectl"])
        XCTAssertEqual(d.terms[0].soundsLike, [])
        XCTAssertEqual(d.agentChanges.map(\.id), ["C1"])
        XCTAssertThrowsError(try d.undo(change: "C2"))
        // Undo the add: the term is gone.
        try d.undo(change: "C1")
        XCTAssertTrue(d.terms.isEmpty)
    }

    func testPassiveSourcesNeedTwoSessionsOrTwoSources() {
        var d = SmartDictionary()
        XCTAssertNil(d.observe(.init(text: "SnackBot", kind: .product, source: .screen, session: "s1"), now: t0))
        XCTAssertNil(d.observe(.init(text: "SnackBot", source: .screen, session: "s1"), now: t0), "The same session counts once")
        XCTAssertTrue(d.terms.isEmpty)
        XCTAssertEqual(d.candidates.map(\.text), ["SnackBot"])
        let second = d.observe(.init(text: "snackbot", source: .screen, session: "s2"), now: day(1))
        XCTAssertEqual(second?.state, .suggested)
        XCTAssertEqual(second?.kind, .product)
        XCTAssertEqual(second?.sources, [.init(source: .screen, count: 2, sessions: ["s1", "s2"])])
        XCTAssertTrue(d.candidates.isEmpty)

        // Two sources in one session are enough too.
        XCTAssertNil(d.observe(.init(text: "Parakeet", source: .screen, session: "s1"), now: t0))
        XCTAssertEqual(d.observe(.init(text: "Parakeet", source: .onScreen, session: "s1"), now: t0)?.state, .suggested)

        // A trusted source makes a suggested term active.
        XCTAssertEqual(d.observe(.init(text: "SnackBot", source: .agent, session: "s3"), now: day(2))?.state, .active)
        // A participant is active at once.
        XCTAssertEqual(d.observe(.init(text: "Dana Ruiz", kind: .person, source: .people, session: "s1"), now: t0)?.state, .active)
        XCTAssertNil(d.term("Dana Ruiz")?.addedBy)
    }

    func testFadeAndVocabulary() throws {
        var d = SmartDictionary()
        d.observe(.init(text: "Old", source: .screen, session: "s1"), now: t0)
        d.observe(.init(text: "Old", source: .screen, session: "s2"), now: t0)
        d.observe(.init(text: "Once", source: .screen, session: "s1"), now: t0)
        try d.add("Kept", by: .person, now: t0)
        XCTAssertEqual(d.fade(now: day(59)), [])
        XCTAssertEqual(d.fade(now: day(61)), ["Old"])
        XCTAssertEqual(d.terms.map(\.text), ["Kept"])
        XCTAssertTrue(d.candidates.isEmpty)

        for n in 0..<520 { try d.add("Term \(n)", by: .agent("a"), now: day(n % 7)) }
        d.markUsed("Term 7", times: 3, now: day(9))
        var pin = SmartDictionary.TermUpdate()
        pin.pinned = true
        try d.update("Term 500", pin, by: .person, now: t0)
        let v = d.vocabulary()
        XCTAssertEqual(v.count, 500)
        XCTAssertEqual(v.prefix(2).map(\.text), ["Term 500", "Term 7"])
    }

    func testTermsInATextAndHeardForms() throws {
        var d = SmartDictionary()
        try d.add("kubectl", soundsLike: ["cube cuddle", "cube cuddle rollout"], by: .person, now: t0)
        try d.add("Café Luna", by: .person, now: t0)
        try d.add("API", by: .person, now: t0)
        XCTAssertEqual(d.heardForms().map(\.heard), ["cube cuddle rollout", "cube cuddle"])
        XCTAssertEqual(d.terms(in: "I just run Cube  cuddle on it").map(\.text), ["kubectl"])
        XCTAssertEqual(d.terms(in: "We met at cafe luna.").map(\.text), ["Café Luna"])
        XCTAssertEqual(d.terms(in: "The therapist was rapid").map(\.text), [], "API is not inside a longer word")
        XCTAssertEqual(d.terms(in: "the API, again").map(\.text), ["API"])
    }

    func testOldFilesStillLoad() throws {
        let json = #"{"terms":[{"text":"Rummage","first_seen":"2026-12-01T00:00:00.000Z","kind":"future_kind"}]}"#
        let d = try AnnotateJSON.decoder().decode(SmartDictionary.self, from: Data(json.utf8))
        XCTAssertEqual(d.terms.first?.text, "Rummage")
        XCTAssertEqual(d.terms.first?.kind, .other)
        XCTAssertEqual(d.terms.first?.state, .active)
        // A round trip keeps every field.
        var full = SmartDictionary()
        try full.add("kubectl", kind: .code, soundsLike: ["cube cuddle"], evidence: .init(session: "s", item: "A3"), by: .agent("x"), now: t0)
        let again = try AnnotateJSON.decoder().decode(SmartDictionary.self, from: AnnotateJSON.encoder().encode(full))
        XCTAssertEqual(again, full)
    }

    // MARK: Store

    func testStoreWritesUnderALockAndParallelWritersKeepEveryTerm() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-dict-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DictionaryStore(url: dir.appendingPathComponent("dictionary.json"))
        XCTAssertEqual(store.load(), SmartDictionary())
        XCTAssertNil(store.stamp)
        let now = t0
        DispatchQueue.concurrentPerform(iterations: 12) { n in
            _ = try? store.update { try $0.add("Term \(n)", by: .agent("agent-\(n % 3)"), now: now) }
        }
        XCTAssertEqual(store.load().terms.count, 12)
        XCTAssertNotNil(store.stamp)
        // A refused change writes nothing and leaves no lock.
        XCTAssertThrowsError(try store.update { try $0.add("", by: .person, now: now) })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["dictionary.json"])
    }

    // MARK: Word finder

    func testFindsTheNamesInAgentText() {
        func names(_ text: String, people: [String] = []) -> [String] {
            TermExtractor.names(in: text, people: people).map { "\($0.text):\($0.kind.rawValue)" }
        }
        XCTAssertEqual(names("The fix for a hung machine is `kubectl rollout restart deploy/espresso-api`."),
                       ["kubectl:code", "espresso-api:code"])
        XCTAssertEqual(names("Run `git status` and open `work.json`, then `--force`."), ["git:code"])
        XCTAssertEqual(names("The SnackBot page calls the GPT-4 endpoint through snack_api and the SLA is 2 days."),
                       ["SnackBot:product", "GPT-4:code", "snack_api:code", "SLA:acronym"])
        // A quote repeats the screen: its typo must not become a word. Three words in capitals are a quote too.
        XCTAssertEqual(names(#"The button says "Order Cofee". It should say "Order Coffee"."#), [])
        XCTAssertEqual(names("The note says DO NOT MOVE TACO TUESDAY and Otto agreed."), ["Otto:other"])
        // One capitalized word at the start of a sentence says nothing. Days are no names.
        XCTAssertEqual(names("Sparkling water shows $48,210.00. Last quarter was $479.80. It moves to Thursday."), [])
        XCTAssertEqual(names("Taco Tuesday moves to Thursday. Tell Priya about the Snack Budget numbers."),
                       ["Taco Tuesday:other", "Priya:other", "Snack Budget:other"])
        // The people of the meeting are people, by the first name too.
        XCTAssertEqual(names("Otto tells everyone. Then Priya Raman checks it.", people: ["Otto Lindqvist", "Priya Raman", "me@example.com"]),
                       ["Otto Lindqvist:person", "Priya Raman:person"])
        // A verb at the start of a sentence has its capital from the sentence. It is no name.
        XCTAssertEqual(names("Asked Dana. Moved Taco Tuesday. Shipping SnackBot today. Planned with Otto."),
                       ["Dana:other", "Taco Tuesday:other", "SnackBot:product", "Otto:other"])
        XCTAssertEqual(names("Quizzed Priya about it.", people: ["Priya Raman"]), ["Priya Raman:person"])
        // Item ids, quarters, a Title Case heading and plain hyphenated words are not terms.
        XCTAssertEqual(names("**A1** is done in Q4. See The Great Snack Budget Review for the follow-up and the sign-in."), [])
        XCTAssertEqual(names("- Fix the decimal\n- Ask Dana\n1. Check SnackBot"), ["Dana:other", "SnackBot:product"])
    }

    func testALexiconFindsUnknownLowercaseWords() {
        let known: Set<String> = ["corrected", "added", "dictionary", "restart", "rollout"]
        let found = TermExtractor.names(in: "I corrected it and added **kubectl** to the dictionary.") { known.contains($0) }
        XCTAssertEqual(found, [.init("kubectl", .other)])
        XCTAssertEqual(TermExtractor.names(in: "`rollout restart` and `kubectl apply`") { known.contains($0) }, [.init("kubectl", .code)])
    }

    // MARK: Sound

    func testPhoneticKeys() {
        XCTAssertEqual(Phonetic.key("kubectl"), "KPKTL")
        XCTAssertEqual(Phonetic.key("cube cuddle"), "KPKTL")
        XCTAssertEqual(Phonetic.key("Rummage"), Phonetic.key("rummidge"))
        XCTAssertEqual(Phonetic.key("espresso-api"), Phonetic.key("Espresso API"))
        XCTAssertEqual(Phonetic.key("cuddle"), "KTL", "A doubled sound counts once")
        XCTAssertEqual(Phonetic.key("data"), "TT", "A vowel between two equal sounds keeps both")
        XCTAssertEqual(Phonetic.key("Otto"), "AT")
        XCTAssertTrue(Phonetic.soundsAlike("kubectl", "cube cuddle"))
        XCTAssertTrue(Phonetic.soundsAlike("Lindqvist", "lindquist"))
        XCTAssertFalse(Phonetic.soundsAlike("Otto", "auto"), "Short keys are not enough")
        XCTAssertFalse(Phonetic.soundsAlike("kubectl", "cube control"))
    }

    func testFindsWhatTheRecognizerWrote() {
        let lines = ["When the machine hangs I just run cube cuddle rollout restart on the espresso API.",
                     "That is the fix? Write that down."]
        XCTAssertEqual(SoundAlike.heardForms(of: "kubectl", in: lines), ["cube cuddle"])
        XCTAssertEqual(SoundAlike.heardForms(of: "espresso-api", in: lines), [], "The same letters are not a mishearing")
        XCTAssertEqual(SoundAlike.heardForms(of: "Otto", in: ["the auto fix"]), [])
        XCTAssertEqual(SoundAlike.heardForms(of: "Rummage", in: ["we opened rummidge again", "Rummage is right here"]), ["rummidge"])
    }
}
