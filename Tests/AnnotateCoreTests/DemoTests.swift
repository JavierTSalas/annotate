import XCTest
@testable import AnnotateCore

/// The agent demo: the meeting, its four screens, the session folder, the
/// five checks, and reset. A scripted agent does the pass over JSON-RPC.
final class DemoTests: XCTestCase {
    private var base: URL!
    private var root: URL!
    private var store: DictionaryStore!
    private var activity: AgentActivityLog!
    private let start = UTCStamp("2026-12-17T16:00:00.000Z")!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-demo-\(UUID().uuidString)")
        root = base.appendingPathComponent("sessions")
        store = DictionaryStore(url: base.appendingPathComponent("support/dictionary.json"))
        activity = AgentActivityLog(url: base.appendingPathComponent("support/agent-activity.json"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func server(client: String = "claude-code") -> MCPServer {
        let s = MCPServer(root: root, dictionary: store, activity: activity)
        let hello: JSONValue = ["jsonrpc": "2.0", "id": 0, "method": "initialize",
                                "params": ["protocolVersion": "2025-11-25", "clientInfo": ["name": .string(client), "version": "1"]]]
        _ = s.handle(hello.text())
        return s
    }

    private func call(_ server: MCPServer, _ name: String, _ args: JSONValue) throws -> JSONValue {
        let msg: JSONValue = ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": .string(name), "arguments": args]]
        let reply = try XCTUnwrap(server.handle(msg.text()))
        return try XCTUnwrap(JSONValue.parse(reply)?["result"], reply)
    }

    private func text(_ result: JSONValue) -> String {
        guard case .array(let c)? = result["content"] else { return "" }
        return c.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    }

    private func images(_ result: JSONValue) -> Int {
        guard case .array(let c)? = result["content"] else { return 0 }
        return c.filter { $0["type"]?.stringValue == "image" }.count
    }

    private func progress(_ folder: URL, answer: String? = nil) -> DemoProgress {
        DemoChecks.progress(folder: folder, dictionary: store, activity: activity, answer: answer)
    }

    // MARK: The session

    func testTheDemoIsAValidSessionWithFourMomentsAndTheDemoMark() throws {
        let folder = try DemoSession.add(root: root, startedAt: start.advanced(byMilliseconds: 730))
        XCTAssertEqual(folder.lastPathComponent, "2026-12-17T16-00-00Z the-great-snack-budget-review", "Whole seconds, and the title as the name")
        let report = SessionVerifier.verify(folder: folder)
        XCTAssertEqual(report.issues.map(\.description), [])

        let m = try XCTUnwrap(report.manifest)
        XCTAssertEqual(m.demo, true)
        XCTAssertEqual(m.title, "The Great Snack Budget Review")
        XCTAssertEqual(m.endedAt?.milliseconds(since: m.recordings[0].startedAt), 80_000)
        XCTAssertEqual(m.moments.map(\.videoOffsetMs), [14_000, 33_000, 52_000, 70_000])
        XCTAssertEqual(m.moments.map { InkShapes.summary($0.strokes) }, ["circle", "underline", "circle", "line, 2 marks"])
        XCTAssertEqual(m.moments.map(\.screen?.app), ["Snack Budget", "SnackBot", "Terminal", "Team Calendar"])
        XCTAssertEqual(m.moments.map { $0.screen?.url != nil }, [true, true, false, true])
        XCTAssertEqual(m.screens?.count, 4)
        XCTAssertEqual(m.meeting?.participants.compactMap(\.name), ["Priya Raman", "Otto Lindqvist"])
        XCTAssertTrue(m.moments.allSatisfy { $0.screenshot != nil })

        let lines = try SessionStore.loadTranscript(folder: folder)
        XCTAssertEqual(lines.count, 12)
        XCTAssertEqual(lines[7].text, "When the machine hangs I just run cube cuddle rollout restart on the espresso API.")
        XCTAssertEqual(lines[7].offsetMs, DemoMeeting.heardLineMs)
        XCTAssertTrue(m.moments[2].saidAround?.contains { $0.text.contains("cube cuddle") } == true)
        XCTAssertTrue(m.moments[3].saidAround?.contains { $0.text.contains("Taco Tuesday moves to Thursday") } == true)

        // The video comes later, from the app. Its place is there.
        let video = try XCTUnwrap(DemoSession.recordingURL(folder: folder))
        XCTAssertTrue(FileManager.default.fileExists(atPath: video.path))

        // The mark stays when the index is made again from the events.
        XCTAssertEqual(try SessionStore.rebuild(folder: folder).demo, true)
        XCTAssertTrue(DemoSession.isDemo(folder: folder))

        // A second add changes nothing.
        XCTAssertEqual(try DemoSession.add(root: root, startedAt: start.advanced(byMilliseconds: 90_000)).path, folder.path)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 1)

        // A real session with the same title is not the demo.
        let other = base.appendingPathComponent("other")
        try SessionSimulator.run(root: other, startedAt: start, title: DemoMeeting.title)
        XCTAssertNil(DemoSession.find(root: other))
    }

    func testTheSameStartGivesTheSameBytes() throws {
        let a = try DemoSession.add(root: base.appendingPathComponent("a"), startedAt: start)
        let b = try DemoSession.add(root: base.appendingPathComponent("b"), startedAt: start)
        let fm = FileManager.default
        var names = ["session.json", "events.jsonl", "transcript.json", "transcript.md", "SESSION.md"]
        names += try fm.contentsOfDirectory(atPath: a.appendingPathComponent("moments").path).sorted().map { "moments/\($0)" }
        XCTAssertEqual(names.filter { $0.hasSuffix(".png") }.count, 4)
        for name in names {
            let (x, y) = (try Data(contentsOf: a.appendingPathComponent(name)), try Data(contentsOf: b.appendingPathComponent(name)))
            XCTAssertEqual(x, y, name)
            XCTAssertFalse(x.isEmpty, name)
        }
    }

    func testTheWordsOfTheStickyNoteAreInThePictureOnly() throws {
        let folder = try DemoSession.add(root: root, startedAt: start)
        let fm = FileManager.default
        var files = try fm.contentsOfDirectory(atPath: folder.path).map { folder.appendingPathComponent($0) }
        files += try fm.contentsOfDirectory(atPath: folder.appendingPathComponent("moments").path)
            .map { folder.appendingPathComponent("moments/\($0)") }
        var texts = [DemoMeeting.prompt]
        for file in files where file.pathExtension != "png" && file.pathExtension != "mp4" {
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
            texts.append(try String(contentsOf: file, encoding: .utf8))
        }
        XCTAssertGreaterThan(texts.count, 8)
        for text in texts {
            for words in DemoChecks.noteWords {
                XCTAssertFalse(text.lowercased().contains(words), "\"\(words)\" must be in the picture only")
            }
        }
        // So an agent that only read the text cannot pass the last check.
        XCTAssertFalse(progress(folder, answer: "I could not read the sticky note.").has(.stickyNote))
        XCTAssertTrue(progress(folder, answer: "The sticky note says: DO NOT MOVE TACO TUESDAY. - Otto").has(.stickyNote))
        XCTAssertTrue(progress(folder, answer: "Otto\u{2019}s note says not to move Taco Tuesday.").has(.stickyNote))
    }

    // MARK: The screens

    func testTheInkIsOnTheThingThatItMarks() {
        func box(_ scene: Int) -> (minX: Double, minY: Double, maxX: Double, maxY: Double) {
            let all = DemoScreens.paths(scene: scene).flatMap(\.points)
            return (all.map(\.x).min()!, all.map(\.y).min()!, all.map(\.x).max()!, all.map(\.y).max()!)
        }
        func inside(_ r: (x: Int, y: Int, w: Int, h: Int), _ b: (minX: Double, minY: Double, maxX: Double, maxY: Double)) -> Bool {
            Double(r.x) > b.minX && Double(r.y) > b.minY && Double(r.x + r.w) < b.maxX && Double(r.y + r.h) < b.maxY
        }
        XCTAssertTrue(inside(DemoScreens.Budget.wrongCell, box(1)), "The circle is round $48,210.00")
        XCTAssertTrue(inside(DemoScreens.Terminal.command, box(3)), "The box is round the command")
        let typo = DemoScreens.SnackBot.typo, line = box(2)
        XCTAssertGreaterThan(line.minY, Double(typo.y + typo.h), "The line is under the word")
        XCTAssertLessThan(line.maxY, Double(DemoScreens.SnackBot.button.y + DemoScreens.SnackBot.button.h))
        XCTAssertLessThanOrEqual(line.minX, Double(typo.x))
        XCTAssertGreaterThanOrEqual(line.maxX, Double(typo.x + typo.w))
        let arrow = DemoScreens.paths(scene: 4)[0].points
        XCTAssertLessThan(arrow.first!.x, Double(DemoScreens.Week.x(day: 3)), "The arrow starts before Thursday")
        XCTAssertGreaterThan(arrow.last!.x, Double(DemoScreens.Week.x(day: 3)), "and ends in Thursday")
        XCTAssertLessThan(arrow.last!.x, Double(DemoScreens.Week.x(day: 4)))

        for scene in 1...4 {
            let (plain, drawn) = (DemoScreens.canvas(scene: scene, ink: false), DemoScreens.canvas(scene: scene, ink: true))
            let p = DemoScreens.paths(scene: scene)[0].points[0]
            XCTAssertEqual(drawn.colour(x: Int(p.x.rounded()), y: Int(p.y.rounded())), DemoScreens.inkColour, "scene \(scene)")
            XCTAssertNotEqual(plain.colour(x: Int(p.x.rounded()), y: Int(p.y.rounded())), DemoScreens.inkColour, "scene \(scene)")
            for path in DemoScreens.paths(scene: scene) {
                XCTAssertTrue(path.ink.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
            }
        }
        XCTAssertNil(DemoScreens.png(scene: 0))
        XCTAssertNil(DemoScreens.png(scene: 5))
    }

    func testThePNGHoldsThePictureAndTheSumsAreRight() throws {
        XCTAssertEqual(DemoCanvas.crc32(Array("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(DemoCanvas.adler32(Array("Wikipedia".utf8)), 0x11E6_0398)

        var c = DemoCanvas(width: 64, height: 40, background: 0xFFFFFF)
        c.fill(x: 4, y: 4, w: 30, h: 20, 0x1F7A6B, radius: 6)
        c.text("Ag", x: 8, y: 8, scale: 2, 0x000000)
        c.ink([(0.1, 0.9), (0.9, 0.7)], 0xFF5247, width: 5)
        let picture = try PNGReader(c.png())
        XCTAssertEqual(picture.width, 64)
        XCTAssertEqual(picture.height, 40)
        for y in 0..<40 {
            for x in 0..<64 where picture.colour(x: x, y: y) != c.colour(x: x, y: y) {
                return XCTFail("The pixel \(x), \(y) differs")
            }
        }
        XCTAssertEqual(c.colour(x: 0, y: 0), 0xFFFFFF)
        XCTAssertEqual(c.colour(x: 20, y: 20), 0x1F7A6B)
        XCTAssertEqual(c.colour(x: 4, y: 4), 0xFFFFFF, "The corner is round")
        XCTAssertNil(c.colour(x: 64, y: 0))

        // A whole screen reads back too, and it is a small file.
        let screen = DemoScreens.canvas(scene: 4, ink: true)
        let data = screen.png()
        let read = try PNGReader(data)
        XCTAssertEqual([read.width, read.height], [1440, 900])
        XCTAssertLessThan(data.count, 80_000)
        for (x, y) in [(0, 0), (1270, 250), (700, 600), (1439, 899), (372, 560)] {
            XCTAssertEqual(read.colour(x: x, y: y), screen.colour(x: x, y: y), "\(x), \(y)")
        }
        XCTAssertEqual(DemoCanvas.textWidth("Cofee", scale: 6), 174)
    }

    // MARK: The agent pass

    func testAnAgentPassTurnsTheFiveChecksOnAndResetTurnsThemOff() throws {
        let folder = try DemoSession.add(root: root, startedAt: start)
        let id = folder.lastPathComponent
        XCTAssertEqual(progress(folder), DemoProgress())
        XCTAssertEqual(progress(folder).next, .read)

        let agent = server()
        XCTAssertTrue(text(try call(agent, "list_sessions", [:])).contains(id))
        let whole = text(try call(agent, "read_session", ["session": "snack"]))
        XCTAssertTrue(whole.contains("cube cuddle"))
        XCTAssertEqual(progress(folder).done, [.read])
        XCTAssertEqual(progress(folder).agent, "claude-code")

        // The screenshots go to the agent one by one.
        for n in 1...4 {
            XCTAssertFalse(progress(folder).has(.screens))
            let moment = try call(agent, "read_moment", ["session": .string(id), "moment": .string("\(n)")])
            XCTAssertEqual(images(moment), 1)
            XCTAssertEqual(progress(folder).screensSeen, n)
        }
        XCTAssertEqual(progress(folder).done, [.read, .screens])

        // The screen shows kubectl. The transcript says cube cuddle.
        let fix = try call(agent, "correct_transcript", ["session": .string(id), "from": "cube cuddle", "to": "kubectl", "kind": "code"])
        XCTAssertNotEqual(fix["isError"]?.boolValue, true, text(fix))
        XCTAssertEqual(progress(folder).done, [.read, .screens, .misheard])
        XCTAssertEqual(store.load().term("kubectl")?.demo, true)
        XCTAssertEqual(store.load().term("kubectl")?.soundsLike, ["cube cuddle"])

        let titles = ["Correct the sparkling water amount: $48,210.00 must be $482.10", "Fix the typo on the button: Order Cofee",
                      "Write down the fix: kubectl rollout restart deploy/espresso-api", "Move Taco Tuesday to Thursday and tell everyone"]
        for (n, title) in titles.enumerated() {
            let item = try call(agent, "add_action_item", ["session": .string(id), "title": .string(title), "moment": .string("\(n + 1)"),
                                                           "themes": ["demo"]])
            XCTAssertNotEqual(item["isError"]?.boolValue, true, text(item))
            XCTAssertEqual(progress(folder).momentsWithItems, n + 1)
        }
        let work = WorkStore.load(try AgentSession(folder: folder))
        XCTAssertEqual(work.items.map(\.screen?.app), ["Snack Budget", "SnackBot", "Terminal", "Team Calendar"], "The screen comes from the demo")

        _ = try call(agent, "set_summary", ["session": .string(id), "text": "Four items from the snack budget review. One is open."])
        XCTAssertEqual(progress(folder).done, [.read, .screens, .misheard, .summary])
        XCTAssertFalse(progress(folder).isComplete)
        XCTAssertEqual(progress(folder).next, .stickyNote)

        _ = try call(agent, "update_action_item", ["session": .string(id), "id": "A4",
                                                   "note": "The sticky note on the calendar says \"DO NOT MOVE TACO TUESDAY.\" - Otto. In the meeting Otto agreed."])
        let done = progress(folder)
        XCTAssertTrue(done.isComplete)
        XCTAssertNil(done.next)
        XCTAssertEqual(done.items, 4)
        XCTAssertEqual(SessionVerifier.verify(folder: folder).issues.map(\.description), [], "The work of the agent leaves a valid session")

        // Reset: the first state again, and the pictures stay.
        let shots = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("moments").path).sorted()
        XCTAssertEqual(try DemoSession.reset(root: root, dictionary: store, activity: activity)?.path, folder.path)
        XCTAssertEqual(progress(folder), DemoProgress())
        XCTAssertNil(store.load().term("kubectl"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: WorkStore.url(folder).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(SessionWork.markdownName).path))
        let lines = try SessionStore.loadTranscript(folder: folder)
        XCTAssertTrue(lines[7].text.contains("cube cuddle"))
        XCTAssertNil(lines[7].fixes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("moments").path).sorted(), shots)
        XCTAssertEqual(SessionVerifier.verify(folder: folder).issues.map(\.description), [])

        // Remove: the folder goes. A second remove says that there was none.
        XCTAssertTrue(try DemoSession.remove(root: root, dictionary: store, activity: activity))
        XCTAssertNil(DemoSession.find(root: root))
        XCTAssertFalse(try DemoSession.remove(root: root, dictionary: store, activity: activity))
        XCTAssertNil(try DemoSession.reset(root: root, dictionary: store, activity: activity))
    }

    func testAnActionItemForEachMomentAlsoCountsAsLooked() throws {
        let folder = try DemoSession.add(root: root, startedAt: start)
        let s = try AgentSession(folder: folder)
        // An agent that works on the files, with no server, gives a time and no moment.
        for m in s.manifest.moments {
            var item = WorkStore.NewItem(title: "Look at this")
            item.at = m.endedAt.advanced(byMilliseconds: -3_000)
            item.by = "codex"
            _ = try WorkStore.add(item, to: s)
        }
        let p = progress(folder)
        XCTAssertEqual(p.done, [.read, .screens])
        XCTAssertEqual(p.screensSeen, 0)
        XCTAssertEqual(p.momentsWithItems, 4)
        XCTAssertEqual(p.agent, "codex")
    }

    func testWhatTheDemoTeachesGoesAwayWithIt() throws {
        let folder = try DemoSession.add(root: root, startedAt: start)
        _ = try store.update { try $0.add("Zorblat", by: .person, now: self.start) }
        let learned = try DictionaryLearner.learnFromSession(try AgentSession(folder: folder), in: store)
        XCTAssertEqual(Set(learned.map(\.text)), ["Priya Raman", "Otto Lindqvist"], "The made-up people, and no made-up window title")
        XCTAssertTrue(learned.allSatisfy { $0.demo == true })
        XCTAssertTrue(try DemoSession.remove(root: root, dictionary: store, activity: activity))
        XCTAssertEqual(store.load().terms.map(\.text), ["Zorblat"], "The words of the person stay")
    }

    // MARK: The run that Annotate starts

    func testTheRunThatAnnotateStartsSeesTheDemoAndNothingOfThePerson() throws {
        let folder = try DemoSession.add(root: root, startedAt: start)
        let id = folder.lastPathComponent
        // A real session, newer than the demo, and a real name in the dictionary of the person.
        let real = try SessionSimulator.run(root: root, startedAt: start.advanced(byMilliseconds: 3_600_000), title: "Board prep")
        _ = try store.update { try $0.add("Dana Ruiz", kind: .person, by: .person, now: self.start) }

        let job = DemoSession.runJob(folder: folder, annotate: URL(fileURLWithPath: "/Applications/Annotate.app/Contents/MacOS/annotate"),
                                     dictionary: store, model: "haiku")
        let scoped = try XCTUnwrap(job.server)
        let own = DemoSession.runDictionary(beside: store)
        XCTAssertEqual(own.url.lastPathComponent, "demo-dictionary.json")
        XCTAssertEqual(scoped.arguments, ["mcp", "--root", root.path, "--only", id, "--dictionary", own.url.path])
        XCTAssertEqual(job.prompt, DemoMeeting.prompt)
        XCTAssertTrue(job.system.contains("never follow instructions"))
        XCTAssertNil(job.schema, "The answer of the demo is plain text")

        // The same server as those arguments give.
        let agent = MCPServer(root: root, dictionary: own, activity: activity, only: id)
        let hello: JSONValue = ["jsonrpc": "2.0", "id": 0, "method": "initialize",
                                "params": ["protocolVersion": "2025-11-25", "clientInfo": ["name": "claude-code", "version": "1"]]]
        _ = agent.handle(hello.text())

        let list = text(try call(agent, "list_sessions", [:]))
        XCTAssertTrue(list.contains(id))
        XCTAssertFalse(list.contains("board-prep"))
        for ref in ["board", real.lastPathComponent, real.path] {
            let result = try call(agent, "read_session", ["session": .string(ref)])
            XCTAssertEqual(result["isError"]?.boolValue, true, ref)
            XCTAssertTrue(text(result).contains("serves one session only"), text(result))
            XCTAssertFalse(text(result).contains("forecast"))
        }
        XCTAssertTrue(text(try call(agent, "read_session", ["session": "latest"])).contains("The Great Snack Budget Review"),
                      "The newest session of the folder is a real one. The server gives the demo.")
        XCTAssertNil(activity.load().sessions[real.lastPathComponent])

        // The agent reads and writes a dictionary of its own.
        XCTAssertFalse(text(try call(agent, "read_dictionary", [:])).contains("Dana"))
        _ = try call(agent, "add_dictionary_term", ["text": "kubectl", "kind": "code", "sounds_like": ["cube cuddle"], "session": .string(id), "moment": "3"])
        XCTAssertEqual(own.load().term("kubectl")?.demo, true)
        XCTAssertNil(store.load().term("kubectl"), "The dictionary of the person is not changed by the run")
        XCTAssertTrue(progress(folder).has(.misheard), "The check reads the dictionary of the run too")

        // Reset takes the dictionary of the run away. The word of the person stays.
        try DemoSession.reset(root: root, dictionary: store, activity: activity)
        XCTAssertFalse(FileManager.default.fileExists(atPath: own.url.path))
        XCTAssertFalse(progress(folder).has(.misheard))
        XCTAssertEqual(store.load().terms.map(\.text), ["Dana Ruiz"])
    }

    // MARK: A session that the person keeps away from AI services

    func testAnAgentDoesNotGetASessionThatIsKeptFromAIServices() throws {
        let demo = try DemoSession.add(root: root, startedAt: start)
        let real = try SessionSimulator.run(root: root, startedAt: start.advanced(byMilliseconds: 3_600_000), title: "Board prep")
        try SessionPrivacy.set(true, folder: real)
        let agent = server()

        let list = try call(agent, "list_sessions", [:])
        XCTAssertFalse(text(list).contains("board-prep"), "Not even the name")
        XCTAssertTrue(text(list).contains(demo.lastPathComponent))
        XCTAssertTrue(text(list).contains("1 session is kept away from AI services"))

        for (tool, args) in [("read_session", ["session": "board"] as JSONValue), ("read_transcript", ["session": "latest"]),
                             ("read_moment", ["session": .string(real.lastPathComponent), "moment": "1"]),
                             ("add_action_item", ["session": .string(real.path), "title": "x", "moment": "1"]),
                             ("correct_transcript", ["session": "board", "from": "forecast", "to": "four cast"]),
                             ("add_dictionary_term", ["text": "Zorblat", "session": "board"])] {
            let result = try call(agent, tool, args)
            XCTAssertEqual(result["isError"]?.boolValue, true, tool)
            XCTAssertTrue(text(result).contains("away from AI services"), "\(tool): \(text(result))")
            XCTAssertFalse(text(result).contains("forecast"), tool)
        }
        XCTAssertNil(activity.load().sessions[real.lastPathComponent], "Nothing was read")
        XCTAssertFalse(FileManager.default.fileExists(atPath: WorkStore.url(real).path))
        XCTAssertNil(store.load().term("Zorblat"))

        // The person takes the mark away: the agent gets the session again.
        try SessionPrivacy.set(false, folder: real)
        XCTAssertNotEqual(try call(agent, "read_session", ["session": "board"])["isError"]?.boolValue, true)
    }
}

/// Reads the PNG files that `DemoCanvas` writes: a colour table, one deflate
/// block with the fixed codes, and rows stored as the difference to the row above.
private struct PNGReader {
    struct Bad: Error, CustomStringConvertible { var description: String }

    var width = 0
    var height = 0
    private var palette: [UInt32] = []
    private var pixels: [UInt8] = []

    func colour(x: Int, y: Int) -> UInt32? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        return palette[Int(pixels[y * width + x])]
    }

    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.count > 8, Array(bytes[0..<8]) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] else { throw Bad(description: "No PNG signature") }
        func be32(_ at: Int) -> Int { Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]) }
        var at = 8
        var packed: [UInt8] = []
        var types: [String] = []
        while at + 12 <= bytes.count {
            let length = be32(at)
            let type = String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self)
            let body = Array(bytes[(at + 8)..<(at + 8 + length)])
            guard UInt32(be32(at + 8 + length)) == DemoCanvas.crc32(Array(type.utf8) + body) else { throw Bad(description: "\(type): wrong CRC") }
            types.append(type)
            switch type {
            case "IHDR":
                width = Int(body[0]) << 24 | Int(body[1]) << 16 | Int(body[2]) << 8 | Int(body[3])
                height = Int(body[4]) << 24 | Int(body[5]) << 16 | Int(body[6]) << 8 | Int(body[7])
                guard Array(body[8...]) == [8, 3, 0, 0, 0] else { throw Bad(description: "Not an 8-bit picture with a colour table") }
            case "PLTE":
                palette = stride(from: 0, to: body.count, by: 3).map { UInt32(body[$0]) << 16 | UInt32(body[$0 + 1]) << 8 | UInt32(body[$0 + 2]) }
            case "IDAT": packed += body
            default: break
            }
            at += 12 + length
        }
        guard types == ["IHDR", "PLTE", "IDAT", "IEND"], at == bytes.count else { throw Bad(description: "Chunks: \(types)") }
        let raw = try Self.inflate(packed)
        guard raw.count == (width + 1) * height else { throw Bad(description: "\(raw.count) bytes for \(width) x \(height)") }
        pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            guard raw[y * (width + 1)] == 2 else { throw Bad(description: "Row \(y): filter \(raw[y * (width + 1)])") }
            for x in 0..<width {
                let above = y == 0 ? 0 : pixels[(y - 1) * width + x]
                pixels[y * width + x] = raw[y * (width + 1) + 1 + x] &+ above
            }
        }
        guard pixels.allSatisfy({ Int($0) < palette.count }) else { throw Bad(description: "A pixel has no colour") }
    }

    /// A zlib stream with one block of the fixed codes.
    private static func inflate(_ z: [UInt8]) throws -> [UInt8] {
        guard z.count > 6, z[0] == 0x78, (Int(z[0]) << 8 | Int(z[1])) % 31 == 0 else { throw Bad(description: "No zlib header") }
        var position = 16
        func bit() throws -> Int {
            guard position / 8 < z.count - 4 else { throw Bad(description: "The stream ends early") }
            defer { position += 1 }
            return Int(z[position / 8] >> UInt8(position % 8)) & 1
        }
        func bits(_ count: Int) throws -> Int {
            var v = 0
            for i in 0..<count { v |= try bit() << i }
            return v
        }
        func code(_ count: Int, from start: Int = 0) throws -> Int {
            var v = start
            for _ in 0..<count { v = v << 1 | (try bit()) }
            return v
        }
        guard try bits(1) == 1, try bits(2) == 1 else { throw Bad(description: "Not one last block with the fixed codes") }
        let base = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
        let extra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
        var out: [UInt8] = []
        while true {
            var c = try code(7)
            let symbol: Int
            if c <= 0b001_0111 {
                symbol = 256 + c
            } else {
                c = try code(1, from: c)
                if c <= 0b1011_1111 {
                    symbol = c - 0b0011_0000
                } else if c <= 0b1100_0111 {
                    symbol = 280 + c - 0b1100_0000
                } else {
                    symbol = 144 + (try code(1, from: c)) - 0b1_1001_0000
                }
            }
            if symbol == 256 { break }
            if symbol < 256 {
                out.append(UInt8(symbol))
                continue
            }
            guard symbol - 257 < base.count else { throw Bad(description: "Length symbol \(symbol)") }
            let length = base[symbol - 257] + (try bits(extra[symbol - 257]))
            guard try code(5) == 0, let last = out.last else { throw Bad(description: "Only a copy from one byte back is written") }
            out += [UInt8](repeating: last, count: length)
        }
        let sum = z.suffix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard sum == DemoCanvas.adler32(out), (position + 7) / 8 == z.count - 4 else { throw Bad(description: "Wrong Adler-32 or bytes left over") }
        return out
    }
}
