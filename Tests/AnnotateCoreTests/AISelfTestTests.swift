import XCTest
@testable import AnnotateCore

/// The "Test" button of a provider: one small call, a clear line for Settings.
final class AISelfTestTests: XCTestCase {
    typealias Scripted = AIProviderTests.Scripted
    typealias Box = AIProviderTests.Box

    static let good: JSONValue = ["ok": true, "word": "annotate"]

    /// A provider that is not set up. A call to it fails the test.
    final class Missing: AIProvider, @unchecked Sendable {
        let id = "missing"
        let label = "Missing"
        let privacyLine = "Nothing leaves the test."
        let leavesDevice = true
        let destination = "a test"
        let calls = Box<AIRequest>()
        func availability() async -> AIAvailability { .missing("Codex is not installed. Install it, then test again.") }
        func complete(_ request: AIRequest) async throws -> AIResponse {
            calls.add(request)
            return AIResponse(json: AISelfTestTests.good)
        }
    }

    /// The first read is the start. Each later read is 1.2 s after it.
    private func clock() -> @Sendable () -> Date {
        let reads = Box<Int>()
        return {
            reads.add(1)
            return Date(timeIntervalSince1970: reads.all.count == 1 ? 1_000 : 1_001.2)
        }
    }

    func testTheRequestHoldsOnlyTheFixedSentence() {
        let request = AISelfTest.request(model: "some-model")
        XCTAssertEqual(request.tool, "submit_check")
        XCTAssertEqual(request.model, "some-model")
        XCTAssertEqual(request.prompt, "Call submit_check with ok true and the word \"annotate\".")
        XCTAssertEqual(request.maxOutputTokens, 200)
        XCTAssertEqual(JSONSchemaCheck.strictProblems(request.schema), [], "The schema of the test must be strict")
        XCTAssertEqual(JSONSchemaCheck.validate(Self.good, against: request.schema), [])
    }

    func testAGoodAnswerGivesWorksWithTheTimeAndTheModel() async {
        // The provider sends text off the Mac, and there is no stored yes: the click on "Test" is the yes.
        let provider = Scripted([.success(Self.good)], leavesDevice: true)
        let logs = Box<AICallLog>()
        let report = await AISelfTest.run(provider: provider, log: { logs.add($0) }, now: clock())
        XCTAssertEqual(report, AISelfTest.Report(ok: true, milliseconds: 1_200, model: "test-model", problem: nil))
        XCTAssertEqual(report.line, "Works. 1.2 s, test-model.")
        XCTAssertEqual(provider.requests.count, 1)
        XCTAssertEqual(provider.requests.first?.prompt, AISelfTest.request().prompt)
        XCTAssertEqual(logs.all.map(\.outcome), [.ok])
        XCTAssertEqual(logs.all.first?.tool, "submit_check")
    }

    func testTheLineHasNoModelWhenTheProviderGivesNone() {
        let report = AISelfTest.Report(ok: true, milliseconds: 840, model: nil, problem: nil)
        XCTAssertEqual(report.line, "Works. 0.8 s.")
        XCTAssertEqual(AISelfTest.Report(ok: false, milliseconds: 5, model: nil, problem: nil).line, "The test failed.")
    }

    func testTheWordIsReadWithoutCase() async {
        let provider = Scripted([.success(["ok": true, "word": "Annotate"])])
        let report = await AISelfTest.run(provider: provider)
        XCTAssertTrue(report.ok)
    }

    func testAWrongAnswerGetsOneRepairTurn() async {
        let wrong: JSONValue = ["ok": true, "word": "hello"]
        let repaired = Scripted([.success(wrong), .success(Self.good)])
        let first = await AISelfTest.run(provider: repaired)
        XCTAssertTrue(first.ok)
        XCTAssertEqual(repaired.requests.count, 2)

        let stuck = Scripted([.success(wrong), .success(["ok": false, "word": "annotate"]), .success(Self.good)])
        let second = await AISelfTest.run(provider: stuck)
        XCTAssertFalse(second.ok)
        XCTAssertNil(second.model)
        XCTAssertEqual(stuck.requests.count, 2, "One repair turn only")
        XCTAssertEqual(second.line, second.problem)
        XCTAssertFalse(second.line.isEmpty)
    }

    func testAnAnswerOfTheWrongShapeFails() async {
        let provider = Scripted([.success(["word": "annotate"]), .success("annotate")])
        let report = await AISelfTest.run(provider: provider)
        XCTAssertFalse(report.ok)
        XCTAssertEqual(provider.requests.count, 2)
    }

    func testAProviderThatIsNotSetUpIsNotCalled() async {
        let provider = Missing()
        let report = await AISelfTest.run(provider: provider, now: clock())
        XCTAssertEqual(report, AISelfTest.Report(ok: false, milliseconds: 1_200, model: nil,
                                                 problem: "Codex is not installed. Install it, then test again."))
        XCTAssertEqual(report.line, "Codex is not installed. Install it, then test again.")
        XCTAssertTrue(provider.calls.all.isEmpty)
    }

    func testAFailureIsShownAsItIsAndIsNotTriedAgain() async {
        let failures: [AIFailure] = [.http(401, "bad key"), .http(500, "down"), .network("offline"), .timeout, .noAnswer,
                                     .agent("the agent stopped")]
        for failure in failures {
            let provider = Scripted([.failure(failure), .success(Self.good)])
            let logs = Box<AICallLog>()
            let report = await AISelfTest.run(provider: provider, log: { logs.add($0) })
            XCTAssertFalse(report.ok, "\(failure)")
            XCTAssertEqual(report.problem, failure.description)
            XCTAssertEqual(provider.requests.count, 1, "The test makes one call: \(failure)")
            XCTAssertEqual(logs.all.last?.outcome, .failed)
        }
    }
}
