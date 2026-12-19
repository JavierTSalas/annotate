import XCTest
@testable import AnnotateCore

/// The dictionary and the agent: what an agent writes teaches the dictionary,
/// the dictionary tools over JSON-RPC, transcript corrections, and the limits.
final class DictionaryAgentTests: XCTestCase {
    private var root: URL!
    private var support: URL!
    private var store: DictionaryStore!
    private var activity: AgentActivityLog!
    private let start = UTCStamp("2026-12-17T04:48:59.120Z")!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-dict-agent-\(UUID().uuidString)")
        root = base.appendingPathComponent("sessions")
        support = base.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = DictionaryStore(url: support.appendingPathComponent("dictionary.json"))
        activity = AgentActivityLog(url: support.appendingPathComponent("agent-activity.json"))
        let folder = try SessionSimulator.run(root: root, startedAt: start, title: "Weekly sync")
        // The recognizer misheard a technical word. The screen had it right.
        var lines = try SessionStore.loadTranscript(folder: folder)
        lines.append(TranscriptSegment(speaker: .others, startedAt: start.advanced(byMilliseconds: 27_000),
                                       endedAt: start.advanced(byMilliseconds: 31_000), offsetMs: 26_000,
                                       text: "When the machine hangs I just run cube cuddle rollout restart on the espresso API."))
        try SessionStore.attachTranscript(lines, folder: folder)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private func session() throws -> AgentSession { try AgentSession.open("weekly", root: root) }

    private func server(readOnly: Bool = false, client: String = "claude-code") -> MCPServer {
        let s = MCPServer(root: root, readOnly: readOnly, dictionary: store, activity: activity)
        let hello: JSONValue = ["jsonrpc": "2.0", "id": 0, "method": "initialize",
                                "params": ["protocolVersion": "2025-11-25", "clientInfo": ["name": .string(client), "version": "1"]]]
        _ = s.handle(hello.text())
        return s
    }

    private func call(_ server: MCPServer, _ name: String, _ args: JSONValue) throws -> JSONValue {
        let msg: JSONValue = ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": .string(name), "arguments": args]]
        let reply = try XCTUnwrap(server.handle(msg.text()))
        XCTAssertFalse(reply.contains("\n"), "One message per line")
        return try XCTUnwrap(JSONValue.parse(reply)?["result"], reply)
    }

    private func items(_ value: JSONValue?) -> [JSONValue] {
        guard case .array(let a)? = value else { return [] }
        return a
    }

    private func text(_ result: JSONValue) -> String {
        guard case .array(let c)? = result["content"] else { return "" }
        return c.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    }

    // MARK: Tools and instructions

    func testTheServerOffersTheDictionaryToolsOnlyWithADictionary() throws {
        let names = { (s: MCPServer) in s.tools.compactMap { $0["name"]?.stringValue } }
        XCTAssertFalse(names(MCPServer(root: root)).contains("read_dictionary"))
        XCTAssertEqual(Array(names(server()).suffix(3)), ["add_dictionary_term", "update_dictionary_term", "correct_transcript"])
        XCTAssertTrue(names(server()).contains("read_dictionary"))
        let readOnly = names(server(readOnly: true))
        XCTAssertTrue(readOnly.contains("read_dictionary"))
        XCTAssertFalse(readOnly.contains { $0.contains("dictionary_term") || $0 == "correct_transcript" })
        XCTAssertTrue(server(readOnly: true).tools.allSatisfy { $0["annotations"]?["readOnlyHint"] == true })

        // Every schema is strict, so that a client in strict mode takes it.
        for tool in server().tools { XCTAssertEqual(tool["inputSchema"]?["additionalProperties"], false) }
        XCTAssertTrue(server().instructionText.contains("machine-made"))
        XCTAssertTrue(server().instructionText.contains("correct_transcript"))
        XCTAssertFalse(server(readOnly: true).instructionText.contains("correct_transcript"))
    }

    // MARK: Agent work teaches the dictionary

    func testWhatAnAgentWritesIsActiveAtOnceWithItsHeardForm() throws {
        let s = server()
        let added = try call(s, "add_action_item", [
            "session": "weekly", "at": "+00:00:27", "title": "Write down the fix for a hung machine",
            "detail": "Otto runs `kubectl rollout restart deploy/espresso-api`. The SnackBot page shows it.", "owner": "Otto",
        ])
        XCTAssertEqual(added["isError"], false)
        XCTAssertTrue(text(added).contains("Dictionary: kubectl (heard as cube cuddle), espresso-api, SnackBot, Otto."), text(added))

        let d = store.load()
        let kubectl = try XCTUnwrap(d.term("kubectl"))
        XCTAssertEqual(kubectl.state, .active)
        XCTAssertEqual(kubectl.kind, .code)
        XCTAssertEqual(kubectl.soundsLike, ["cube cuddle"])
        XCTAssertEqual(kubectl.addedBy, "claude-code")
        XCTAssertEqual(kubectl.sources, [.init(source: .agent, count: 1, sessions: ["2026-12-17T04-48-59Z weekly-sync"])])
        XCTAssertEqual(kubectl.evidence.first?.item, "A1")
        XCTAssertEqual(kubectl.evidence.first?.by, "claude-code")
        XCTAssertEqual(d.term("espresso-api")?.soundsLike, [], "The same letters are not a mishearing")
        XCTAssertEqual(d.term("SnackBot")?.kind, .product)
        XCTAssertEqual(Set(d.agentChanges.map(\.term)), ["kubectl", "espresso-api", "SnackBot", "Otto"])

        // The same work again counts nothing twice. New words of a note come in.
        let note = try call(s, "update_action_item", ["session": "weekly", "id": "A1", "note": "Checked with Priya on the GPT-4 run."])
        XCTAssertTrue(text(note).contains("Dictionary: Priya, GPT-4."), text(note))
        XCTAssertEqual(store.load().term("kubectl")?.sources.first?.count, 1)
        let summary = try call(s, "set_summary", ["session": "weekly", "text": "The fix is `kubectl`. Nothing else is open."])
        XCTAssertFalse(text(summary).contains("Dictionary:"), text(summary))
        XCTAssertEqual(store.load().terms.count, 6)

        // A server with no dictionary learns nothing and says nothing.
        let plain = MCPServer(root: root)
        XCTAssertFalse(text(try call(plain, "log_work", ["session": "weekly", "kind": "note", "text": "Saw the NewThing page."])).contains("Dictionary"))
        XCTAssertNil(store.load().term("NewThing"))
    }

    func testThePeopleAndTheScreensOfASession() throws {
        let folder = try session().folder
        var m = try SessionStore.load(folder: folder)
        m.screens = [ScreenChange(at: start.advanced(byMilliseconds: 2_000), ScreenContext(app: "Google Chrome", window: "(3) SnackBot orders"))]
        try AnnotateJSON.encoder().encode(m).write(to: folder.appendingPathComponent(SessionStore.manifestName))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("session.json"))) as? [String: Any])
        json["meeting"] = ["provider": "google_meet", "provider_name": "Google Meet", "participants": [
            ["name": "Priya Raman", "email": "priya@example.com", "source": "calendar"],
            ["name": "Me Myself", "source": "calendar", "is_self": true],
        ]]
        try JSONSerialization.data(withJSONObject: json).write(to: folder.appendingPathComponent("session.json"))

        let learned = try DictionaryLearner.learnFromSession(try session(), in: store)
        XCTAssertEqual(learned.map(\.text), ["Priya Raman"])
        var d = store.load()
        XCTAssertEqual(d.term("Priya Raman")?.kind, .person)
        XCTAssertEqual(d.term("Priya Raman")?.state, .active)
        XCTAssertNil(d.term("Me Myself"))
        XCTAssertEqual(d.candidates.map(\.text), ["SnackBot"], "A window title waits for a second session")
        // The person's first name in agent text is the person.
        _ = try call(server(), "log_work", ["session": "weekly", "kind": "note", "text": "Asked Priya about the numbers."])
        d = store.load()
        XCTAssertEqual(d.terms.map(\.text), ["Priya Raman"])
        XCTAssertEqual(d.term("Priya Raman")?.sources.map(\.source), [.people, .agent])
    }

    // MARK: Dictionary tools

    func testAddUpdateAndReadRoundTrip() throws {
        let s = server()
        let added = try call(s, "add_dictionary_term", [
            "text": "kubectl", "kind": "code", "sounds_like": ["cube cuddle"], "session": "weekly", "moment": "2",
            "note": "on the terminal screenshot",
        ])
        XCTAssertEqual(added["isError"], false, text(added))
        XCTAssertEqual(text(added), "In the dictionary: kubectl · code · active · heard as: cube cuddle · from agent 1")
        XCTAssertEqual(added["structuredContent"]?["sounds_like"], ["cube cuddle"])
        XCTAssertEqual(added["structuredContent"]?["added_by"], "claude-code")
        let evidence = try XCTUnwrap(store.load().term("kubectl")?.evidence.first)
        XCTAssertEqual(evidence.session, "2026-12-17T04-48-59Z weekly-sync")
        XCTAssertNotNil(evidence.moment)
        XCTAssertEqual(evidence.note, "on the terminal screenshot")

        // A term needs no session.
        XCTAssertEqual(try call(s, "add_dictionary_term", ["text": "Dana Ruiz", "kind": "person"])["isError"], false)
        let updated = try call(s, "update_dictionary_term", ["text": "KUBECTL", "add_sounds_like": ["cube control"], "kind": "product"])
        XCTAssertEqual(updated["structuredContent"]?["sounds_like"], ["cube cuddle", "cube control"])
        XCTAssertEqual(updated["structuredContent"]?["kind"], "product")

        let all = try call(s, "read_dictionary", [:])
        XCTAssertTrue(text(all).hasPrefix("2 terms."), text(all))
        XCTAssertTrue(text(all).contains("kubectl · product · active · heard as: cube cuddle, cube control"))
        let people = try call(s, "read_dictionary", ["kind": "person"])
        XCTAssertEqual(people["structuredContent"]?["count"], 1)
        XCTAssertTrue(text(try call(s, "read_dictionary", ["text": "cube"])).contains("kubectl"))

        // An ignored term is out of the default list, and in the list of ignored terms.
        XCTAssertEqual(try call(s, "update_dictionary_term", ["text": "Dana Ruiz", "state": "ignored", "note": "A typo."])["isError"], false)
        XCTAssertTrue(text(try call(s, "read_dictionary", [:])).hasPrefix("1 terms."))
        XCTAssertTrue(text(try call(s, "read_dictionary", ["state": "ignored"])).contains("Dana Ruiz"))

        // The activity log has the writes that named a session, with the client.
        let noted = try XCTUnwrap(activity.load().sessions["2026-12-17T04-48-59Z weekly-sync"])
        XCTAssertEqual(noted.lastWrite?.tool, "add_dictionary_term")
        XCTAssertEqual(noted.lastWrite?.client, "claude-code")
    }

    func testTheLimitsComeBackAsToolErrors() throws {
        try store.update { d in
            try d.add("Rummage", by: .person, now: .now())
            try d.add("Cofee", by: .person, now: .now())
            var ignore = SmartDictionary.TermUpdate()
            ignore.state = .ignored
            try d.update("Cofee", ignore, by: .person, now: .now())
        }
        let s = server()
        func refused(_ name: String, _ args: JSONValue, _ part: String, file: StaticString = #filePath, line: UInt = #line) throws {
            let r = try call(s, name, args)
            XCTAssertEqual(r["isError"], true, text(r), file: file, line: line)
            XCTAssertTrue(text(r).contains(part), text(r), file: file, line: line)
        }
        try refused("update_dictionary_term", ["text": "Rummage", "rename": "Rummage Labs"], "pinned or typed")
        try refused("update_dictionary_term", ["text": "Rummage", "state": "ignored"], "pinned or typed")
        try refused("add_dictionary_term", ["text": "cofee"], "An agent cannot bring it back")
        try refused("update_dictionary_term", ["text": "Cofee", "state": "active"], "An agent cannot bring it back")
        try refused("add_dictionary_term", ["text": "kubectl", "sounds_like": ["the"]], "cannot be a sounds_like form")
        try refused("add_dictionary_term", ["text": "kubectl", "kind": "verb"], "kind must be one of")
        try refused("update_dictionary_term", ["text": "Nope", "kind": "code"], "No term \"Nope\"")
        try refused("add_dictionary_term", ["text": "kubectl", "session": "nothing-like-this"], "No session")
        try refused("add_dictionary_term", [:], "Missing argument: text")
        // A heard form is welcome on the person's term.
        XCTAssertEqual(try call(s, "update_dictionary_term", ["text": "Rummage", "add_sounds_like": ["rummidge"]])["isError"], false)
        XCTAssertEqual(store.load().term("Rummage")?.soundsLike, ["rummidge"])
        XCTAssertEqual(store.load().terms.count, 2, "A refused call stores nothing")
    }

    // MARK: Transcript corrections

    func testCorrectTranscriptFixesOnePlaceKeepsTheOriginalAndTeachesThePair() throws {
        let s = server()
        let before = text(try call(s, "read_transcript", ["session": "weekly"]))
        XCTAssertTrue(before.hasPrefix("The transcript is machine-made."), before)
        XCTAssertTrue(before.contains("5. [04:49:26Z +00:00:26] others: When the machine hangs I just run cube cuddle rollout"), before)

        let fixed = try call(s, "correct_transcript", ["session": "weekly", "from": "Cube Cuddle", "to": "kubectl", "kind": "code"])
        XCTAssertEqual(fixed["isError"], false, text(fixed))
        XCTAssertTrue(text(fixed).hasPrefix("Fixed line 5: cube cuddle → kubectl. It now reads: When the machine hangs I just run kubectl rollout restart"), text(fixed))
        XCTAssertTrue(text(fixed).contains("Dictionary: kubectl · code · active · heard as: cube cuddle · from agent 1 · used 1"), text(fixed))
        XCTAssertEqual(fixed["structuredContent"]?["line"], 5)

        // The files of the session: the fix shows everywhere, and the original stays.
        let folder = try session().folder
        let line = try XCTUnwrap(SessionStore.loadTranscript(folder: folder).last)
        XCTAssertEqual(line.text, "When the machine hangs I just run kubectl rollout restart on the espresso API.")
        XCTAssertEqual(line.originalText, "When the machine hangs I just run cube cuddle rollout restart on the espresso API.")
        XCTAssertEqual(line.fixes?.map(\.from), ["cube cuddle"])
        XCTAssertEqual(line.fixes?.first?.by, "claude-code")
        XCTAssertEqual(line.fixes?.first?.term, "kubectl")
        for file in ["SESSION.md", "transcript.md"] {
            let md = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(md.contains("I just run kubectl rollout restart on the espresso API. (fixed: cube cuddle → kubectl)"), file)
        }
        XCTAssertTrue(try String(contentsOf: folder.appendingPathComponent("SESSION.md"), encoding: .utf8).contains("The transcript is machine-made."))
        let check = SessionVerifier.verify(folder: folder)
        XCTAssertTrue(check.isValid, "\(check)")

        // The dictionary: the pair, one use, and the change in the list of agent changes.
        let d = store.load()
        XCTAssertEqual(d.term("kubectl")?.soundsLike, ["cube cuddle"])
        XCTAssertEqual(d.term("kubectl")?.uses, 1)
        XCTAssertEqual(d.agentChanges.first?.action, .corrected)
        XCTAssertEqual(d.agentChanges.first?.note, "cube cuddle → kubectl")

        // The next read shows the mark, the line numbers and the terms.
        let after = try call(s, "read_transcript", ["session": "weekly", "around": "+00:00:27", "window_seconds": 5])
        XCTAssertTrue(text(after).contains("others: When the machine hangs I just run kubectl rollout restart on the espresso API. (fixed: cube cuddle → kubectl)"), text(after))
        XCTAssertTrue(text(after).contains("Dictionary terms in these lines: kubectl (heard as: cube cuddle)"), text(after))
        XCTAssertEqual(after["structuredContent"]?["line_numbers"], [4, 5])
        XCTAssertEqual(items(items(after["structuredContent"]?["lines"]).last?["fixes"]).first?["to"], "kubectl")
        XCTAssertTrue(text(try call(s, "read_timeline", ["session": "weekly"])).contains("(fixed: cube cuddle → kubectl)"))

        // A second fix of the same words has nothing to find, and says why.
        let again = try call(s, "correct_transcript", ["session": "weekly", "from": "cube cuddle", "to": "kubectl"])
        XCTAssertEqual(again["isError"], true)
        XCTAssertTrue(text(again).contains("may be fixed already"), text(again))
    }

    func testCorrectTranscriptFindsTheLineByNumberOrTime() throws {
        let s = server()
        // "the" is in several lines: the agent must say which.
        let many = try call(s, "correct_transcript", ["session": "weekly", "from": "the", "to": "that"])
        XCTAssertEqual(many["isError"], true)
        XCTAssertTrue(text(many).contains("\"the\" is in lines 1, 2, 5. Pass line, or a time."), text(many))
        // A common word is fixed in its place, and is not learned as a heard form.
        let byLine = try call(s, "correct_transcript", ["session": "weekly", "from": "row", "to": "Rho", "line": 4])
        XCTAssertEqual(byLine["isError"], false, text(byLine))
        XCTAssertEqual(store.load().term("Rho")?.soundsLike, ["row"])
        let common = try call(s, "correct_transcript", ["session": "weekly", "from": "the", "to": "Thee", "at": "+00:00:06"])
        XCTAssertEqual(common["isError"], false, text(common))
        XCTAssertTrue(text(common).hasPrefix("Fixed line 2: the → Thee."), text(common))
        XCTAssertEqual(store.load().term("Thee")?.soundsLike, [], "\"the\" must never be replaced everywhere")
        // A rewrite of a sentence teaches no word.
        let sentence = try call(s, "correct_transcript", [
            "session": "weekly", "line": 3, "from": "And which line item drives that", "to": "And which of the line items drives that number",
        ])
        XCTAssertEqual(sentence["isError"], false, text(sentence))
        XCTAssertFalse(text(sentence).contains("Dictionary"), text(sentence))
        XCTAssertEqual(store.load().terms.map(\.text).sorted(), ["Rho", "Thee"])
        // Wrong places come back as tool errors with the facts.
        XCTAssertTrue(text(try call(s, "correct_transcript", ["session": "weekly", "from": "x", "to": "y", "line": 99])).contains("The transcript has 5 lines"))
        XCTAssertTrue(text(try call(s, "correct_transcript", ["session": "weekly", "from": "forecast", "to": "Forecast", "line": 4])).contains("Line 4 does not have"))
        XCTAssertTrue(SessionVerifier.verify(folder: try session().folder).isValid)
    }

    func testALexiconKeepsAnOrdinaryWordOutOfTheHeardForms() throws {
        let s = MCPServer(root: root, dictionary: store, activity: activity, isKnownWord: { ["row", "hosting"].contains($0) })
        let fixed = try call(s, "correct_transcript", ["session": "weekly", "from": "row", "to": "Rho"])
        XCTAssertEqual(fixed["isError"], false, text(fixed))
        XCTAssertEqual(try session().transcript[3].text, "This Rho. Hosting costs doubled since October.")
        XCTAssertEqual(store.load().term("Rho")?.soundsLike, [], "A replace of every \"row\" would change correct text")
        // Two words are safe to learn, also when each is an ordinary word.
        _ = try call(s, "correct_transcript", ["session": "weekly", "from": "cube cuddle", "to": "kubectl"])
        XCTAssertEqual(store.load().term("kubectl")?.soundsLike, ["cube cuddle"])
    }

    func testOrdinarySpeechAndAcronymsAreFixedInPlaceAndNotLearned() throws {
        let lexicon: @Sendable (String) -> Bool = { ["slot", "sort", "anything", "telling", "row", "cube", "cuddle"].contains($0) }
        // One known word, and phrases of mostly common words, are ordinary speech.
        for ordinary in ["slot", "any sort", "if anything", "you know it's", "can't i can't", "this telling", "the"] {
            XCTAssertTrue(SmartDictionary.isOrdinarySpeech(ordinary, isKnownWord: lexicon), ordinary)
        }
        // A rare pair of known words, and a word the lexicon does not know, can be heard forms.
        for heard in ["cube cuddle", "icps", "rummidge"] {
            XCTAssertFalse(SmartDictionary.isOrdinarySpeech(heard, isKnownWord: lexicon), heard)
        }
        XCTAssertTrue(SmartDictionary.isAcronym("ICPs"))
        XCTAssertTrue(SmartDictionary.isAcronym("API"))
        XCTAssertFalse(SmartDictionary.isAcronym("Icypeas"))
        XCTAssertFalse(SmartDictionary.isAcronym("Is"))

        // An agent cannot add ordinary speech as a heard form. The person can.
        var d = SmartDictionary()
        let now = UTCStamp("2026-12-19T00:21:31.000Z")!
        XCTAssertThrowsError(try d.add("slop", soundsLike: ["slot"], by: .agent("claude-code"), isKnownWord: lexicon, now: now)) {
            guard case .unsafeHeardForm = $0 as? DictionaryFailure else { return XCTFail("\($0)") }
        }
        var u = SmartDictionary.TermUpdate()
        u.addSoundsLike = ["any sort"]
        try d.add("Answered", by: .agent("claude-code"), now: now)
        XCTAssertThrowsError(try d.update("Answered", u, by: .agent("claude-code"), isKnownWord: lexicon, now: now))
        XCTAssertNoThrow(try d.add("Rho", soundsLike: ["row"], by: .person, isKnownWord: lexicon, now: now))

        // Pairs learned before the rule no longer rewrite correct speech. A person's pair still does.
        var old = SmartDictionary()
        old.terms = [
            DictionaryTerm(text: "slop", soundsLike: ["slot"], firstSeen: now, addedBy: "claude-code"),
            DictionaryTerm(text: "Answered", soundsLike: ["any sort"], firstSeen: now, addedBy: "claude-code"),
            DictionaryTerm(text: "Icypeas", soundsLike: ["icps"], firstSeen: now, addedBy: "claude-code"),
            DictionaryTerm(text: "kubectl", soundsLike: ["cube cuddle"], firstSeen: now, addedBy: "claude-code"),
            DictionaryTerm(text: "Rho", soundsLike: ["row"], firstSeen: now, addedBy: "me"),
        ]
        func line(_ text: String) -> TranscriptSegment {
            TranscriptSegment(speaker: .me, startedAt: now, endedAt: now.advanced(byMilliseconds: 1_000), offsetMs: 0, text: text)
        }
        let lines = [line("We also need a slot for Gemini, any sort of slot."), line("Our ICPs like icps and cube cuddle."),
                     line("This row.")]
        let fixed = TranscriptFixer.apply(old, to: lines, isKnownWord: lexicon, now: now).segments.map(\.text)
        XCTAssertEqual(fixed, ["We also need a slot for Gemini, any sort of slot.", "Our ICPs like Icypeas and kubectl.", "This Rho."])
    }

    func testCorrectTranscriptCanFixWithoutTeaching() throws {
        let s = MCPServer(root: root, dictionary: store, activity: activity, isKnownWord: { ["row", "hosting"].contains($0) })
        let fixed = try call(s, "correct_transcript", ["session": "weekly", "from": "cube cuddle", "to": "kubectl", "teach": false])
        XCTAssertEqual(fixed["isError"], false, text(fixed))
        XCTAssertTrue(text(fixed).contains("The dictionary is unchanged."), text(fixed))
        XCTAssertNil(store.load().term("kubectl"))
        XCTAssertTrue(try session().transcript.contains { $0.text.contains("kubectl") })
    }

    // MARK: The replace pass

    func testTheReplacePassUsesTheHeardFormsAndCanBeUndone() throws {
        var d = SmartDictionary()
        let now = UTCStamp("2026-12-18T00:00:00.000Z")!
        try d.add("kubectl", soundsLike: ["cube cuddle", "cube cuddle rollout"], by: .agent("a"), now: now)
        try d.add("Dana Ruiz", soundsLike: ["donna reese"], by: .person, now: now)
        try d.add("Reese's", soundsLike: ["reese"], by: .person, now: now)
        func line(_ text: String) -> TranscriptSegment {
            TranscriptSegment(speaker: .me, startedAt: now, endedAt: now.advanced(byMilliseconds: 1_000), offsetMs: 0, text: text)
        }
        let lines = [line("Cube  cuddle is down, said Donna Reese."), line("The cube cuddles are fine."), line("Nothing here.")]
        let result = TranscriptFixer.apply(d, to: lines, now: now)
        XCTAssertEqual(result.segments.map(\.text), ["kubectl is down, said Dana Ruiz.", "The cube cuddles are fine.", "Nothing here."])
        XCTAssertEqual(result.fixes, 2)
        XCTAssertEqual(result.used, ["kubectl": 1, "Dana Ruiz": 1])
        XCTAssertEqual(result.segments[0].originalText, "Cube  cuddle is down, said Donna Reese.")
        XCTAssertEqual(result.segments[0].fixes?.map(\.from), ["Cube  cuddle", "Donna Reese"])
        XCTAssertEqual(result.segments[0].fixes?.first?.by, "dictionary")
        XCTAssertNil(result.segments[1].originalText, "A longer word is not cut")
        // A second pass changes nothing.
        XCTAssertEqual(TranscriptFixer.apply(d, to: result.segments, now: now).fixes, 0)
        // Undo puts the line back as the recognizer wrote it.
        var undone = result.segments
        XCTAssertEqual(TranscriptFixer.undo(&undone, at: 0).count, 2)
        XCTAssertEqual(undone, lines)
        XCTAssertEqual(TranscriptFixer.undo(&undone, at: 2), [])
        // An ignored term replaces nothing.
        var ignore = SmartDictionary.TermUpdate()
        ignore.state = .ignored
        try d.update("kubectl", ignore, by: .person, now: now)
        XCTAssertEqual(TranscriptFixer.apply(d, to: lines, now: now).segments[0].text, "Cube  cuddle is down, said Dana Ruiz.")
    }

    // MARK: Demo

    func testADemoTeachesOnlyThroughItsAgentAndItsTermsGoAwayWithIt() throws {
        let folder = try session().folder
        var m = try SessionStore.load(folder: folder)
        m.demo = true
        m.screens = [ScreenChange(at: start.advanced(byMilliseconds: 2_000), ScreenContext(app: "SnackBot", window: "SnackBot orders"))]
        try AnnotateJSON.encoder().encode(m).write(to: folder.appendingPathComponent(SessionStore.manifestName))
        XCTAssertTrue(SessionVerifier.verify(folder: folder).isValid)
        XCTAssertEqual(try DictionaryLearner.learnFromSession(try session(), in: store), [])
        XCTAssertEqual(try DictionaryLearner.learnFromScreenText("SnackBot Orders", session: try session(), in: store), [])
        XCTAssertTrue(store.load().candidates.isEmpty)

        try store.update { try $0.add("Rummage", by: .person, now: .now()) }
        let s = server()
        _ = try call(s, "add_dictionary_term", ["text": "espresso-api", "session": "weekly"])
        _ = try call(s, "correct_transcript", ["session": "weekly", "from": "cube cuddle", "to": "kubectl"])
        XCTAssertEqual(store.load().terms.filter { $0.demo == true }.map(\.text), ["espresso-api", "kubectl"])
        let gone = try store.update { $0.removeDemoTerms() }
        XCTAssertEqual(gone, ["espresso-api", "kubectl"])
        XCTAssertEqual(store.load().terms.map(\.text), ["Rummage"])
        XCTAssertTrue(store.load().changes.isEmpty)
    }
}
