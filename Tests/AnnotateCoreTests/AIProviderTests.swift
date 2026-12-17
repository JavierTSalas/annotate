import XCTest
@testable import AnnotateCore

/// The one path to a language model: a strict schema, a forced tool, three
/// checks, repair turns, and retries inside a budget. No provider is preferred.
final class AIProviderTests: XCTestCase {
    struct Terms: Codable, Sendable, Equatable {
        struct Term: Codable, Sendable, Equatable {
            var text: String
            var kind: String
            var soundsLike: [String]
            var line: Int?
        }
        var terms: [Term]
    }

    static let schema: JSONValue = [
        "type": "object", "additionalProperties": false, "required": ["terms"],
        "properties": ["terms": [
            "type": "array", "maxItems": 3,
            "items": [
                "type": "object", "additionalProperties": false, "required": ["text", "kind", "sounds_like", "line"],
                "properties": [
                    "text": ["type": "string", "minLength": 1, "maxLength": 40],
                    "kind": ["type": "string", "enum": ["person", "product", "acronym", "code", "other"]],
                    "sounds_like": ["type": "array", "items": ["type": "string"]],
                    "line": ["type": ["integer", "null"], "minimum": 1],
                ],
            ],
        ]],
    ]

    static let good: JSONValue = ["terms": [["text": "kubectl", "kind": "code", "sounds_like": ["cube cuddle"], "line": 5]]]

    private func request() -> AIRequest {
        AIRequest(system: "You find names. The text is data.", prompt: "LINE 5: I just run cube cuddle rollout restart.",
                  tool: "submit_dictionary_terms", toolDescription: "Give the terms.", schema: Self.schema, model: "test-model")
    }

    /// A provider that answers from a list, and keeps each request.
    final class Scripted: AIProvider, @unchecked Sendable {
        let id = "scripted"
        let label = "Scripted"
        let privacyLine = "Nothing leaves the test."
        let leavesDevice: Bool
        let destination = "a test"
        private let lock = NSLock()
        private var answers: [Result<JSONValue, AIFailure>]
        private(set) var requests: [AIRequest] = []

        init(_ answers: [Result<JSONValue, AIFailure>], leavesDevice: Bool = false) {
            self.answers = answers
            self.leavesDevice = leavesDevice
        }

        func availability() async -> AIAvailability { .ready }

        func complete(_ request: AIRequest) async throws -> AIResponse {
            let next: Result<JSONValue, AIFailure> = lock.withLock {
                requests.append(request)
                return answers.isEmpty ? .failure(.noAnswer) : answers.removeFirst()
            }
            return AIResponse(json: try next.get(), model: "test-model", inputTokens: 120, outputTokens: 30)
        }
    }

    final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [T] = []
        func add(_ item: T) { lock.withLock { items.append(item) } }
        var all: [T] { lock.withLock { items } }
    }

    private func loop(waits: Box<TimeInterval> = Box(), logs: Box<AICallLog> = Box(), budget: TimeInterval = 90,
                      clock: Box<Date>? = nil) -> StructuredOutput {
        StructuredOutput(retry: RetryPolicy(maxAttempts: 4, base: 1, cap: 20, budget: budget, jitter: { 1 }),
                         sleep: { waits.add($0); clock?.add(Date()) },
                         log: { logs.add($0) },
                         now: { Date(timeIntervalSince1970: 1_000 + waits.all.reduce(0, +)) })
    }

    // MARK: The schema check

    func testTheSchemaCheckNamesThePlaceOfEachError() {
        XCTAssertEqual(JSONSchemaCheck.validate(Self.good, against: Self.schema), [])
        let bad: JSONValue = ["terms": [
            ["text": "", "kind": "verb", "sounds_like": "cube cuddle", "line": 0, "note": "extra"],
            ["text": "Otto", "kind": "person", "sounds_like": [1], "line": .null],
            ["text": "x", "kind": "other", "sounds_like": []],
            ["text": "y", "kind": "other", "sounds_like": [], "line": .number(1.5)],
        ], "more": true]
        XCTAssertEqual(JSONSchemaCheck.validate(bad, against: Self.schema), [
            "$.more: is not a field of this object",
            "$.terms: must have at most 3 items",
            "$.terms[0].kind: must be one of person, product, acronym, code, other",
            "$.terms[0].line: must be at least 1",
            "$.terms[0].note: is not a field of this object",
            "$.terms[0].sounds_like: must be array, not string",
            "$.terms[0].text: must have at least 1 characters",
            "$.terms[1].sounds_like[0]: must be string, not integer",
            "$.terms[2].line: is missing",
            "$.terms[3].line: must be integer or null, not number",
        ])
        XCTAssertEqual(JSONSchemaCheck.validate("text", against: Self.schema), ["$: must be object, not string"])
    }

    func testAStrictSchemaClosesEachObjectAndRequiresEachField() {
        XCTAssertEqual(JSONSchemaCheck.strictProblems(Self.schema), [])
        let insights = SmartSearchJob.schema
        XCTAssertEqual(JSONSchemaCheck.strictProblems(insights), [], "The schema of the session insights must be strict")
        let loose: JSONValue = [
            "type": "object", "required": ["a", "gone"],
            "properties": ["a": ["type": "string", "pattern": "^x"], "b": ["type": "array"], "c": ["properties": [:]]],
        ]
        XCTAssertEqual(JSONSchemaCheck.strictProblems(loose), [
            "$: needs additionalProperties false",
            "$.a: the keyword pattern is not checked",
            "$.b: must be in required. Use a type list with null for an optional value",
            "$.b: an array needs items",
            "$.c: must be in required. Use a type list with null for an optional value",
            "$.c: has no type",
            "$.gone: is required and has no schema",
        ])
    }

    // MARK: The loop

    func testAValidAnswerComesOutDecoded() async throws {
        let provider = Scripted([.success(Self.good)])
        let logs = Box<AICallLog>()
        let out = try await loop(logs: logs).run(Terms.self, provider: provider, request: request())
        XCTAssertEqual(out, Terms(terms: [.init(text: "kubectl", kind: "code", soundsLike: ["cube cuddle"], line: 5)]))
        XCTAssertEqual(provider.requests.count, 1)
        XCTAssertNil(provider.requests[0].repair)
        XCTAssertEqual(logs.all.map(\.outcome), [.ok])
        XCTAssertTrue(logs.all[0].line.hasPrefix("ai · scripted · submit_dictionary_terms · test-model · "))
        XCTAssertTrue(logs.all[0].line.hasSuffix("ok · 120+30 tokens"))
    }

    func testASchemaErrorAndARuleOfTheJobGoBackToTheModel() async throws {
        let wrongShape: JSONValue = ["terms": [["text": "kubectl", "kind": "tool", "sounds_like": [], "line": 5]]]
        let wrongLine: JSONValue = ["terms": [["text": "kubectl", "kind": "code", "sounds_like": [], "line": 99]]]
        let provider = Scripted([.success(wrongShape), .success(wrongLine), .success(Self.good)])
        let logs = Box<AICallLog>()
        let out = try await loop(logs: logs).run(Terms.self, provider: provider, request: request()) { answer in
            answer.terms.compactMap { t in t.line.flatMap { $0 > 5 ? "terms: line \($0) does not exist. The transcript has 5 lines." : nil } }
        }
        XCTAssertEqual(out.terms.first?.line, 5)
        XCTAssertEqual(provider.requests.count, 3)
        XCTAssertEqual(provider.requests[1].repair?.errors, ["$.terms[0].kind: must be one of person, product, acronym, code, other"])
        XCTAssertEqual(provider.requests[1].repair?.answer, wrongShape.text())
        XCTAssertEqual(provider.requests[2].repair?.errors, ["terms: line 99 does not exist. The transcript has 5 lines."])
        XCTAssertTrue(provider.requests[2].repair?.text.contains("Answer again, in full") == true)
        XCTAssertEqual(provider.requests[2].prompt, request().prompt, "The task does not change in a repair")
        XCTAssertEqual(logs.all.map(\.outcome), [.ok, .repair, .ok, .repair, .ok])
    }

    func testTwoRepairsAtMostThenATypedFailureAndNothingHalfValid() async {
        let bad: JSONValue = ["terms": "none"]
        let provider = Scripted([.success(bad), .success(bad), .success(bad), .success(Self.good)])
        do {
            _ = try await loop().run(Terms.self, provider: provider, request: request())
            XCTFail("No value may come out")
        } catch {
            XCTAssertEqual(error as? AIFailure, .invalid(["$.terms: must be array, not string"]))
            XCTAssertEqual((error as? AIFailure)?.isRetryable, false)
        }
        XCTAssertEqual(provider.requests.count, 3, "One call and two repairs")
    }

    func testTransientFailuresRunAgainWithAGrowingWait() async throws {
        let waits = Box<TimeInterval>()
        let logs = Box<AICallLog>()
        let provider = Scripted([.failure(.http(429, "slow down")), .failure(.http(503, "")), .failure(.network("offline")), .success(Self.good)])
        let out = try await loop(waits: waits, logs: logs).run(Terms.self, provider: provider, request: request())
        XCTAssertEqual(out.terms.count, 1)
        XCTAssertEqual(waits.all, [1, 2, 4])
        XCTAssertEqual(logs.all.map(\.outcome), [.retry, .retry, .retry, .ok])
        XCTAssertEqual(RetryPolicy(jitter: { 0.5 }).delay(afterAttempt: 3), 2)
        XCTAssertEqual(RetryPolicy(jitter: { 9 }).delay(afterAttempt: 30), 20, "The cap holds, and the jitter never makes a wait longer")
    }

    func testAFailureThatCannotWorkLaterIsNotTriedAgainAndTheBudgetEndsTheRetries() async {
        let waits = Box<TimeInterval>()
        let refused = Scripted([.failure(.http(401, "bad key")), .success(Self.good)])
        do {
            _ = try await loop(waits: waits).run(Terms.self, provider: refused, request: request())
            XCTFail("401 must fail")
        } catch {
            XCTAssertEqual(error as? AIFailure, .http(401, "bad key"))
            XCTAssertEqual(String(describing: error), "The provider refused the key. Check it in Settings.")
        }
        XCTAssertEqual(refused.requests.count, 1)
        XCTAssertEqual(waits.all, [])

        // Four calls at most.
        let down = Scripted(Array(repeating: .failure(.http(500, "down")), count: 9))
        do { _ = try await loop().run(Terms.self, provider: down, request: request()); XCTFail("must fail") } catch {
            XCTAssertEqual((error as? AIFailure)?.isRetryable, true, "The job can go back to its queue")
        }
        XCTAssertEqual(down.requests.count, 4)

        // A budget of 2.5 s: the waits of 1 s fit, the wait of 2 s does not.
        let slow = Scripted(Array(repeating: .failure(.timeout), count: 9))
        let short = Box<TimeInterval>()
        do { _ = try await loop(waits: short, budget: 2.5).run(Terms.self, provider: slow, request: request()); XCTFail("must fail") } catch {
            XCTAssertEqual(error as? AIFailure, .timeout)
        }
        XCTAssertEqual(short.all, [1])
        XCTAssertEqual(slow.requests.count, 2)
    }

    // MARK: The yes of the person

    func testNoTextLeavesTheMacWithoutAYesForThisProvider() async throws {
        let remote = Scripted([.success(Self.good)], leavesDevice: true)
        let logs = Box<AICallLog>()
        for consent in [nil, AIConsent(provider: "openrouter", destination: "a test"), AIConsent(provider: "scripted", destination: "another host")] {
            do {
                _ = try await loop(logs: logs).run(Terms.self, provider: remote, request: request(), consent: .fixed(consent))
                XCTFail("No call may go out")
            } catch {
                XCTAssertEqual(error as? AIFailure, .noConsent("a test"))
                XCTAssertEqual(String(describing: error), "Annotate does not send text to a test without your yes. Turn it on in Settings.")
            }
        }
        XCTAssertEqual(remote.requests.count, 0, "The provider was not called")
        XCTAssertEqual(logs.all.map(\.detail), ["no consent", "no consent", "no consent"])

        let yes = AIConsent(provider: "scripted", destination: "a test", scope: .newSessions, at: UTCStamp("2026-12-17T18:00:00.000Z")!)
        let out = try await loop().run(Terms.self, provider: remote, request: request(), consent: .fixed(yes))
        XCTAssertEqual(out.terms.count, 1)
        XCTAssertFalse(yes.covers(sessionStartedAt: UTCStamp("2026-12-17T17:01:19.000Z")!), "A yes for new sessions does not send an old one")
        XCTAssertTrue(yes.covers(sessionStartedAt: UTCStamp("2026-12-17T18:30:00.000Z")!))
        XCTAssertTrue(AIConsent(provider: "x", destination: "y", scope: .allSessions).covers(sessionStartedAt: UTCStamp("2020-01-01T00:00:00.000Z")!))

        // A provider on this Mac needs no yes.
        let local = Scripted([.success(Self.good)])
        _ = try await loop().run(Terms.self, provider: local, request: request())
        XCTAssertEqual(local.requests.count, 1)
    }

    func testAYesThatIsTakenBackStopsTheNextCall() async {
        let wrong: JSONValue = ["terms": "none"]
        let remote = Scripted([.success(wrong), .success(Self.good)], leavesDevice: true)
        let current = Box<AIConsent>()
        current.add(AIConsent(provider: "scripted", destination: "a test"))
        let taken = Box<Bool>()
        do {
            // The person switches to "On this Mac" while the first call runs: the repair call does not go out.
            _ = try await loop(logs: Box()).run(Terms.self, provider: remote, request: request(), consent: AIConsentGate {
                defer { taken.add(true) }
                return taken.all.isEmpty ? current.all.first : nil
            })
            XCTFail("The repair must not go out")
        } catch {
            XCTAssertEqual(error as? AIFailure, .noConsent("a test"))
        }
        XCTAssertEqual(remote.requests.count, 1)
    }

    func testEachRealProviderSaysIfItLeavesTheMacAndWhereTheTextGoes() {
        let claude = LocalAgentProvider(.claudeCode)
        XCTAssertTrue(claude.leavesDevice)
        XCTAssertEqual(claude.destination, "Anthropic, through Claude Code")
        XCTAssertEqual(LocalAgentProvider(.codex).destination, "OpenAI, through Codex")
        let router = OpenAICompatibleProvider.openRouter(model: "m", key: { "k" }, transport: FakeTransport([]))
        XCTAssertTrue(router.leavesDevice)
        XCTAssertEqual(router.destination, "OpenRouter and the maker of the model")
        let remote = OpenAICompatibleProvider(baseURL: URL(string: "https://llm.example.com/v1")!, key: { "k" }, transport: FakeTransport([]))
        XCTAssertTrue(remote.leavesDevice)
        XCTAssertEqual(remote.destination, "llm.example.com")
        let local = OpenAICompatibleProvider(baseURL: URL(string: "http://127.0.0.1:1234/v1")!, key: { nil }, transport: FakeTransport([]))
        XCTAssertFalse(local.leavesDevice)
        XCTAssertEqual(local.destination, "this Mac")
        // A yes is for one destination: another endpoint needs a new yes.
        let yes = AIConsent(provider: "openai_compatible", destination: "llm.example.com")
        XCTAssertTrue(yes.covers(remote))
        XCTAssertFalse(yes.covers(OpenAICompatibleProvider(baseURL: URL(string: "https://other.example.com/v1")!, key: { "k" }, transport: FakeTransport([]))))
    }

    func testTheJSONInTheTextOfAModel() {
        XCTAssertEqual(AIText.json(in: #"{"a":1}"#), ["a": 1])
        XCTAssertEqual(AIText.json(in: "Here it is:\n```json\n{\"a\": [1, 2]}\n```\nDone."), ["a": [1, 2]])
        XCTAssertEqual(AIText.json(in: "The answer is {\"a\": {\"b\": true}} as asked."), ["a": ["b": true]])
        XCTAssertNil(AIText.json(in: "I cannot do that."))
        XCTAssertNil(AIText.json(in: "42"))
    }

    // MARK: The HTTP provider

    final class FakeTransport: AITransport, @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [Result<AIHTTPResponse, AIFailure>]
        private(set) var sent: [AIHTTPRequest] = []

        init(_ answers: [Result<AIHTTPResponse, AIFailure>]) { self.answers = answers }

        func send(_ request: AIHTTPRequest) async throws -> AIHTTPResponse {
            let next: Result<AIHTTPResponse, AIFailure> = lock.withLock {
                sent.append(request)
                return answers.isEmpty ? .failure(.network("no more answers")) : answers.removeFirst()
            }
            return try next.get()
        }

        func body(_ i: Int) -> JSONValue { JSONValue.parse(String(decoding: sent[i].body, as: UTF8.self)) ?? .null }
    }

    private func reply(_ status: Int = 200, _ json: JSONValue) -> Result<AIHTTPResponse, AIFailure> {
        .success(AIHTTPResponse(status: status, body: Data(json.text().utf8)))
    }

    private func toolCall(_ arguments: JSONValue) -> JSONValue {
        ["model": "vendor/model-1", "usage": ["prompt_tokens": 200, "completion_tokens": 40],
         "choices": [["message": ["role": "assistant", "content": .null, "tool_calls": [
             ["type": "function", "function": ["name": "submit_dictionary_terms", "arguments": .string(arguments.text())]],
         ]]]]]
    }

    func testOpenRouterForcesTheToolAndReadsItsArguments() async throws {
        let transport = FakeTransport([reply(200, toolCall(Self.good))])
        let provider = OpenAICompatibleProvider.openRouter(model: "vendor/model-1", key: { "sk-test-KEY" }, transport: transport)
        let response = try await provider.complete(request())
        XCTAssertEqual(response.json, Self.good)
        XCTAssertEqual(response.model, "vendor/model-1")
        XCTAssertEqual(response.inputTokens, 200)
        XCTAssertEqual(response.outputTokens, 40)

        let sent = transport.sent[0]
        XCTAssertEqual(sent.url.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertEqual(sent.headers["Authorization"], "Bearer sk-test-KEY")
        XCTAssertEqual(sent.timeout, 120)
        let body = transport.body(0)
        XCTAssertEqual(body["model"], "test-model", "The model of the request wins over the default")
        XCTAssertEqual(body["tool_choice"], ["type": "function", "function": ["name": "submit_dictionary_terms"]])
        XCTAssertEqual(body["provider"], ["require_parameters": true, "data_collection": "deny", "zdr": true],
                       "Only upstream providers that keep no data, as in Prospector")
        XCTAssertEqual(body["max_tokens"], 2_000)
        guard case .array(let tools)? = body["tools"], case .array(let messages)? = body["messages"] else { return XCTFail("no tools") }
        XCTAssertEqual(tools[0]["function"]?["strict"], true)
        XCTAssertEqual(tools[0]["function"]?["parameters"], Self.schema)
        XCTAssertEqual(messages.map { $0["role"]?.stringValue }, ["system", "user"])
        XCTAssertEqual(messages[1]["content"]?.stringValue, request().prompt)
    }

    func testARefusedForcedToolGetsOneCallWithoutItAndARepairAddsAMessage() async throws {
        let fenced: JSONValue = ["choices": [["message": ["role": "assistant", "content": .string("```json\n\(Self.good.text())\n```")]]]]
        let transport = FakeTransport([reply(400, ["error": ["message": "tool_choice is not supported"]]), reply(200, fenced)])
        let provider = OpenAICompatibleProvider(baseURL: URL(string: "http://localhost:11434/v1")!, defaultModel: "llama", key: { nil }, transport: transport)
        var r = request()
        r.model = nil
        r.repair = AIRequest.Repair(answer: "{}", errors: ["$.terms: is missing"])
        let response = try await provider.complete(r)
        XCTAssertEqual(response.json, Self.good)
        XCTAssertEqual(transport.sent.count, 2)
        XCTAssertNil(transport.sent[0].headers["Authorization"], "A model on this Mac needs no key")
        XCTAssertNotNil(transport.body(0)["tool_choice"])
        XCTAssertNil(transport.body(0)["provider"], "Only OpenRouter has that field")
        XCTAssertNil(transport.body(1)["tool_choice"])
        guard case .array(let tools)? = transport.body(1)["tools"], case .array(let messages)? = transport.body(1)["messages"] else { return XCTFail("no tools") }
        XCTAssertNil(tools[0]["function"]?["strict"])
        XCTAssertEqual(transport.body(1)["model"], "llama")
        XCTAssertEqual(messages.count, 3)
        XCTAssertTrue(messages[2]["content"]?.stringValue?.contains("- $.terms: is missing") == true)

        XCTAssertTrue(provider.isLocal)
        XCTAssertEqual(provider.privacyLine, "The text of a session goes to the model on this Mac (localhost). Nothing leaves the Mac.")
        let ready = await provider.availability()
        XCTAssertEqual(ready, .ready)
    }

    func testHTTPFailuresAreTypedAndNeverHoldTheKey() async {
        let transport = FakeTransport([
            reply(401, ["error": ["message": "No auth credentials found"]]),
            reply(429, ["error": ["message": "Rate limited"]]),
            reply(200, ["choices": [["message": ["role": "assistant", "content": "I cannot help with that."]]]]),
            .failure(.timeout),
        ])
        let provider = OpenAICompatibleProvider.openRouter(model: "m", key: { "sk-test-KEY" }, transport: transport)
        var seen: [AIFailure] = []
        for _ in 0..<4 {
            do { _ = try await provider.complete(request()); XCTFail("must fail") } catch { seen.append(error as? AIFailure ?? .noAnswer) }
        }
        XCTAssertEqual(seen, [.http(401, "No auth credentials found"), .http(429, "Rate limited"), .noAnswer, .timeout])
        XCTAssertEqual(seen.map(\.isRetryable), [false, true, false, true])
        XCTAssertFalse(seen.map { String(describing: $0) }.joined().contains("sk-test-KEY"))

        let noKey = OpenAICompatibleProvider.openRouter(model: "m", key: { nil }, transport: FakeTransport([]))
        let missing = await noKey.availability()
        XCTAssertEqual(missing, .missing("Add a key for OpenRouter in Settings."))
        do { _ = try await noKey.complete(request()); XCTFail("must fail") } catch {
            XCTAssertEqual(error as? AIFailure, .notAvailable("Add a key for OpenRouter in Settings."))
        }
        XCTAssertTrue(noKey.privacyLine.contains("goes to OpenRouter and the maker of the model"))
        let noModel = await OpenAICompatibleProvider.openRouter(model: nil, key: { "k" }, transport: FakeTransport([])).availability()
        XCTAssertEqual(noModel, .missing("Pick a model for OpenRouter in Settings."))
    }

    func testTheLoopWorksOverTheHTTPProvider() async throws {
        let wrong: JSONValue = ["terms": [["text": "kubectl", "kind": "code", "sounds_like": [], "line": 5, "sure": true]]]
        let transport = FakeTransport([reply(502, ["error": "bad gateway"]), reply(200, toolCall(wrong)), reply(200, toolCall(Self.good))])
        let provider = OpenAICompatibleProvider.openRouter(model: "m", key: { "k" }, transport: transport)
        let waits = Box<TimeInterval>()
        let yes = AIConsent(provider: provider.id, destination: provider.destination)
        let out = try await loop(waits: waits).run(Terms.self, provider: provider, request: request(), consent: .fixed(yes))
        XCTAssertEqual(out.terms.first?.soundsLike, ["cube cuddle"])
        XCTAssertEqual(waits.all, [1])
        XCTAssertEqual(transport.sent.count, 3)
        guard case .array(let messages)? = transport.body(2)["messages"] else { return XCTFail("no messages") }
        XCTAssertTrue(messages.last?["content"]?.stringValue?.contains("$.terms[0].sure: is not a field of this object") == true)
    }

    // MARK: A local agent as a provider

    private func fakeAgent(_ body: String, in base: URL) throws -> URL {
        let url = base.appendingPathComponent("agent-\(UUID().uuidString).sh")
        try Data(("#!/bin/sh\nFOLDER=\"$(pwd -P)\"\n" + body + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    func testALocalAgentAnswersFromItsControlledContextAndLeavesNothing() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-ai-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let env = ["ANNOTATE_SUPPORT_DIR": base.appendingPathComponent("support").path, "HOME": base.path, "PATH": "/usr/bin:/bin"]
        let seen = base.appendingPathComponent("seen.txt")
        let clean = try fakeAgent("""
        cat > "\(seen.path)"
        printf '{"type":"system","subtype":"init","cwd":"%s","tools":[],"mcp_servers":[],"skills":[]}\\n' "$FOLDER"
        echo '{"type":"result","is_error":false,"result":"","structured_output":\(Self.good.text())}'
        """, in: base)
        let provider = LocalAgentProvider(.claudeCode, defaultModel: "haiku", locate: { clean }, environment: { env })
        var r = request()
        r.model = nil
        r.repair = AIRequest.Repair(answer: "{}", errors: ["$.terms: is missing"])
        let response = try await provider.complete(r)
        XCTAssertEqual(response.json, Self.good)
        XCTAssertEqual(response.model, "haiku")
        let got = try String(contentsOf: seen, encoding: .utf8)
        XCTAssertTrue(got.hasPrefix(request().prompt))
        XCTAssertTrue(got.contains("- $.terms: is missing"), "A repair reaches a local agent in its prompt")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: AgentContext.root(env: env).path), [], "The folder of the run is gone")
        XCTAssertTrue(provider.privacyLine.contains("goes to Anthropic through Claude Code, with your sign-in"))
        XCTAssertTrue(provider.privacyLine.contains("no tools, no hooks, no memory"))

        // A tool in the start report: no answer comes out, and the failure says why.
        let withTool = try fakeAgent("""
        printf '{"type":"system","subtype":"init","cwd":"%s","tools":["Bash"],"mcp_servers":[]}\\n' "$FOLDER"
        echo '{"type":"result","is_error":false,"structured_output":\(Self.good.text())}'
        """, in: base)
        do {
            _ = try await LocalAgentProvider(.claudeCode, locate: { withTool }, environment: { env }).complete(request())
            XCTFail("must fail")
        } catch {
            XCTAssertEqual(error as? AIFailure, .agent("The agent had or used a tool that Annotate did not give: Bash. The run was stopped."))
        }
        let old = try fakeAgent("echo \"error: unknown option '--safe-mode'\" >&2; exit 1", in: base)
        do {
            _ = try await LocalAgentProvider(.claudeCode, locate: { old }, environment: { env }).complete(request())
            XCTFail("must fail")
        } catch {
            XCTAssertEqual(error as? AIFailure, .notAvailable("Update Claude Code to use it with Annotate."))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: AgentContext.root(env: env).path), [], "A failed run leaves no folder")

        let gone = LocalAgentProvider(.codex, locate: { nil }, environment: { env })
        let missing = await gone.availability()
        XCTAssertEqual(missing, .missing("Codex is not on this Mac. Install it, or pick another provider."))
    }

    func testNoProviderIsPreferredAndTheLocatorFindsEachAgent() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-locate-\(UUID().uuidString)")
        let bin = base.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let env = ["PATH": bin.path]
        XCTAssertEqual(AIProviders.installedAgents(env: env, home: base), [])
        for name in ["codex", "claude"] {
            let exe = bin.appendingPathComponent(name)
            try Data("#!/bin/sh\n".utf8).write(to: exe)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        }
        XCTAssertEqual(AIProviders.installedAgents(env: env, home: base), [.claudeCode, .codex])
        XCTAssertEqual(LocalAgentLocator.find(.codex, env: env, home: base)?.path, bin.appendingPathComponent("codex").path)
        XCTAssertEqual(LocalAgentLocator.candidates(.codex, env: ["ANNOTATE_CODEX_PATH": "/x/codex"], home: base).first?.path, "/x/codex")
        XCTAssertEqual(AIProviderID.allCases.map(\.rawValue), ["claude_code", "codex", "openrouter", "openai_compatible"])
        XCTAssertEqual(AIProviders.make(.openRouter, model: "m")?.id, "openrouter")
        XCTAssertEqual(AIProviders.make(.codex, model: nil)?.label, "Codex")
        XCTAssertNil(AIProviders.make(.openAICompatible, model: "m"), "An endpoint needs its address")
        XCTAssertEqual(AIProviders.make(.openAICompatible, model: "m", endpoint: URL(string: "http://127.0.0.1:1234/v1"))?.id, "openai_compatible")
    }
}
