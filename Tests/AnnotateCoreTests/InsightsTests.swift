import XCTest
@testable import AnnotateCore

/// Workstream L, sessions app: insights through Claude Code.
final class InsightsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-insights-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func copyExample() throws -> URL {
        let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/2026-12-17T04-48-59Z weekly-sync", isDirectory: true)
        let dest = root.appendingPathComponent(example.lastPathComponent, isDirectory: true)
        try FileManager.default.copyItem(at: example, to: dest)
        return dest
    }

    private let now = UTCStamp("2026-12-17T06:00:00.000Z")!

    private let answer = """
    {"title":"Q4 forecast and hosting costs","summary":"The team looks at why the Q4 forecast changed.",
     "topics":["Q4 forecast","Hosting costs"],"tags":["Finance","forecast","finance"],"keywords":["October","hosting"],
     "action_items":["Check the hosting bill"],"chapters":[{"offset_ms":14000,"title":"Hosting"},{"offset_ms":1000,"title":"Forecast"}]}
    """

    func testParsesStructuredOutput() throws {
        let env = #"{"type":"result","is_error":false,"result":"","structured_output":"# + answer + "}"
        let i = try InsightsParser.parse(Data(env.utf8), model: "haiku", source: "s", now: now)
        XCTAssertEqual(i.title, "Q4 forecast and hosting costs")
        XCTAssertEqual(i.tags, ["finance", "forecast"])
        XCTAssertEqual(i.chapters.map(\.offsetMs), [1_000, 14_000])
        XCTAssertEqual(i.actionItems, ["Check the hosting bill"])
        XCTAssertEqual(i.model, "haiku")
    }

    func testParsesJSONInsideTheResultText() throws {
        let text = "Here it is:\n```json\n" + answer + "\n```"
        let env = try JSONSerialization.data(withJSONObject: ["type": "result", "result": text])
        XCTAssertEqual(try InsightsParser.parse(env, model: "sonnet", source: "s", now: now).topics.count, 2)
        XCTAssertEqual(try InsightsParser.parse(Data(answer.utf8), model: "sonnet", source: "s", now: now).keywords.count, 2)
    }

    func testReportsAnError() {
        let env = #"{"type":"result","is_error":true,"result":"Not logged in"}"#
        XCTAssertThrowsError(try InsightsParser.parse(Data(env.utf8), model: "haiku", source: "s", now: now)) {
            XCTAssertTrue("\($0)".contains("Not logged in"))
        }
        XCTAssertThrowsError(try InsightsParser.parse(Data("nothing".utf8), model: "haiku", source: "s", now: now))
    }

    func testPromptHasTheTranscriptInkAndPeople() throws {
        let folder = try copyExample()
        let input = try InsightsMaker.input(folder: folder)
        let (prompt, source) = (input.prompt(), input.source)
        XCTAssertTrue(prompt.contains("[21500] Me: This row. Hosting costs doubled since October."))
        XCTAssertTrue(prompt.contains("(ink)"))
        XCTAssertTrue(prompt.contains("Calendar title: Weekly sync"))
        XCTAssertTrue(source.hasPrefix("v1-4-2-"))
        let lines = prompt.split(separator: "\n").filter { $0.hasPrefix("[") }
        XCTAssertEqual(lines.count, 6)
    }

    func testLongTranscriptKeepsStartAndEnd() {
        let start = UTCStamp("2026-12-17T04:00:00.000Z")!
        let segs = (0..<5_000).map { i in
            TranscriptSegment(speaker: .others, startedAt: start.advanced(byMilliseconds: Int64(i) * 1000),
                              endedAt: start.advanced(byMilliseconds: Int64(i) * 1000 + 900), offsetMs: Int64(i) * 1000,
                              text: "line \(i) with some words")
        }
        let m = SessionManifest(id: "x", startedAt: start)
        let p = InsightsPrompt.make(manifest: m, transcript: segs, meetingTitle: nil, people: [], maxCharacters: 10_000)
        XCTAssertLessThan(p.count, 12_000)
        XCTAssertTrue(p.contains("line 0 with"))
        XCTAssertTrue(p.contains("line 4999 with"))
        XCTAssertTrue(p.contains("middle of the meeting left out"))
    }

    func testStaleAfterANewTranscriptAndSearchable() throws {
        let folder = try copyExample()
        XCTAssertTrue(InsightsMaker.needsInsights(folder: folder))
        let source = try InsightsMaker.input(folder: folder).source
        try InsightsParser.parse(Data(answer.utf8), model: "haiku", source: source, now: now).save(folder: folder)
        XCTAssertFalse(InsightsMaker.needsInsights(folder: folder))

        let library = SessionLibrary(root: root, syncQueueURL: nil)
        let entry = try XCTUnwrap(library.refresh().first)
        XCTAssertFalse(entry.needsInsights)
        XCTAssertEqual(entry.insights?.summary, "The team looks at why the Q4 forecast changed.")
        let hit = try XCTUnwrap(library.search("bill").first)
        XCTAssertEqual(hit.place, .insights)
        XCTAssertEqual(hit.snippet, "Check the hosting bill")

        var t = try SessionStore.loadTranscript(folder: folder)
        t[0].text = "Changed words."
        try AnnotateJSON.encoder().encode(t).write(to: folder.appendingPathComponent("transcript.json"))
        XCTAssertTrue(InsightsMaker.needsInsights(folder: folder))
    }

    func testTitleFallsBackToInsights() throws {
        let folder = try copyExample()
        let url = folder.appendingPathComponent("session.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["title"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        try InsightsParser.parse(Data(answer.utf8), model: "haiku", source: "old", now: now).save(folder: folder)
        let e = try XCTUnwrap(SessionLibrary(root: root, syncQueueURL: nil).refresh().first)
        XCTAssertEqual(e.displayTitle, "Q4 forecast and hosting costs")
        XCTAssertTrue(e.needsInsights)
    }

    func testRunnerArgumentsAndAFakeClaude() async throws {
        let runner = ClaudeCodeRunner(executable: URL(fileURLWithPath: "/bin/echo"), model: .haiku)
        XCTAssertEqual(Array(runner.arguments.prefix(5)), ["-p", "--model", "haiku", "--output-format", "json"])
        XCTAssertTrue(runner.arguments.contains("--json-schema"))
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(InsightsPrompt.schema.utf8)))

        // A fake claude that reads the prompt and answers with structured output.
        let fake = root.appendingPathComponent("claude")
        let body = #"{"type":"result","is_error":false,"structured_output":"# + answer.replacingOccurrences(of: "\n", with: " ") + "}"
        try Data("#!/bin/sh\ncat > /dev/null\ncat <<'JSON'\n\(body)\nJSON\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        XCTAssertEqual(ClaudeLocator.find(env: ["ANNOTATE_CLAUDE_PATH": fake.path], home: root), fake)

        let folder = try copyExample()
        let made = try await InsightsMaker.make(folder: folder, runner: ClaudeCodeRunner(executable: fake, model: .sonnet))
        XCTAssertEqual(made.model, "sonnet")
        XCTAssertEqual(SessionInsights.load(folder: folder), made)
        XCTAssertFalse(InsightsMaker.needsInsights(folder: folder))

        let off = ClaudeCodeRunner(executable: fake, model: .off)
        do { _ = try await off.run(prompt: "x"); XCTFail("off must not run") } catch {
            XCTAssertEqual(error as? ClaudeCodeRunner.Failure, .off)
        }
    }

    func testSettingKey() throws {
        var s = AnnotateSettings()
        // The default is private: the model of this Mac.
        XCTAssertEqual(s.sessionInsightsModel, .device)
        XCTAssertFalse(InsightsModel.device.usesClaude)
        XCTAssertFalse(InsightsModel.sonnet.accepts(maker: "device"))
        XCTAssertTrue(InsightsModel.device.accepts(maker: "sonnet"))
        try s.set(.sessionInsightsModel, to: "Sonnet")
        XCTAssertEqual(s.value(for: .sessionInsightsModel), "sonnet")
        XCTAssertThrowsError(try s.set(.sessionInsightsModel, to: "gpt"))
        let data = try AnnotateJSON.encoder().encode(s)
        XCTAssertEqual(try AnnotateJSON.decoder().decode(AnnotateSettings.self, from: data).sessionInsightsModel, .sonnet)
        let bad = try AnnotateJSON.decoder().decode(AnnotateSettings.self, from: Data(#"{"session_insights_model":"opus9"}"#.utf8))
        XCTAssertEqual(bad.sessionInsightsModel, .device)
    }
}
