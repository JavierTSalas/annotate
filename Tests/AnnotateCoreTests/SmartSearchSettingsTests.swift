import XCTest
@testable import AnnotateCore

/// Smart search is on by default and private. Every provider has the same standing, and a
/// provider that sends text off this Mac is used only after the yes of the person.
final class SmartSearchSettingsTests: XCTestCase {
    private func settings(_ id: AIProviderID?, model: String? = nil, endpoint: String? = nil) -> AnnotateSettings {
        var s = AnnotateSettings()
        s.setAIProvider(id, model: model, endpoint: endpoint)
        return s
    }

    func testOnByDefaultOnThisMacWithNoProviderPreferred() {
        let s = AnnotateSettings()
        XCTAssertEqual(s.sessionInsightsModel, .device)
        XCTAssertEqual(InsightsModel.device.label, "On this Mac (private)")
        XCTAssertNil(s.aiProvider)
        XCTAssertNil(s.makeAIProvider())
        XCTAssertFalse(s.smartSearchLeavesDevice)
        // Each provider has a name, a line and a hint of the same kind. None is first by rule.
        for id in AIProviderID.allCases {
            XCTAssertFalse(id.label.isEmpty)
            XCTAssertFalse(id.summary.isEmpty)
            XCTAssertFalse(id.modelHint.isEmpty)
        }
    }

    func testEachProviderIsMadeFromTheSettings() {
        XCTAssertEqual(settings(.claudeCode).makeAIProvider()?.id, "claude_code")
        XCTAssertEqual((settings(.claudeCode).makeAIProvider() as? LocalAgentProvider)?.defaultModel, "haiku")
        XCTAssertEqual(settings(.codex, model: "gpt-x").makeAIProvider()?.id, "codex")
        XCTAssertEqual((settings(.codex).makeAIProvider() as? LocalAgentProvider)?.defaultModel, nil)
        XCTAssertEqual(settings(.openRouter, model: "a/b").makeAIProvider()?.destination, "OpenRouter and the maker of the model")
        XCTAssertNil(settings(.openAICompatible).makeAIProvider(), "An endpoint needs its URL")
        let local = settings(.openAICompatible, model: "llama", endpoint: "http://localhost:11434/v1").makeAIProvider()
        XCTAssertEqual(local?.leavesDevice, false)
        let remote = settings(.openAICompatible, model: "m", endpoint: "https://llm.example.com/v1").makeAIProvider()
        XCTAssertEqual(remote?.leavesDevice, true)
        XCTAssertEqual(remote?.destination, "llm.example.com")
    }

    /// The bug of the guide: a cloud provider was on before the warning. Now nothing changes
    /// until the yes from the warning comes with the choice.
    func testACloudProviderWaitsForTheWarningAndItsYes() {
        for id in [AIProviderID.claudeCode, .codex, .openRouter] {
            var s = settings(id, model: "m")
            let p = s.makeAIProvider()!
            XCTAssertEqual(s.chooseSmartSearch(.provider), .askFirst(provider: id, destination: p.destination), id.rawValue)
            XCTAssertEqual(s.sessionInsightsModel, .device, "nothing changed before the yes")
            XCTAssertNil(s.aiConsent)
            // A yes for another provider does not count.
            let other = AIConsent(provider: "other", destination: p.destination)
            XCTAssertEqual(s.chooseSmartSearch(.provider, consent: other), .askFirst(provider: id, destination: p.destination))
            let yes = AIConsent(provider: p.id, destination: p.destination)
            XCTAssertEqual(s.chooseSmartSearch(.provider, consent: yes), .applied)
            XCTAssertEqual(s.sessionInsightsModel, .provider)
            XCTAssertEqual(s.aiConsent, yes)
            XCTAssertTrue(s.smartSearchLeavesDevice)
            XCTAssertFalse(s.smartSearchWaitsForYes)
        }
    }

    func testAProviderOnThisMacNeedsNoYesAndNoProviderMeansSetup() {
        var s = settings(.openAICompatible, model: "llama", endpoint: "http://127.0.0.1:1234/v1")
        XCTAssertEqual(s.chooseSmartSearch(.provider), .applied)
        XCTAssertFalse(s.smartSearchLeavesDevice)
        var none = AnnotateSettings()
        XCTAssertEqual(none.chooseSmartSearch(.provider), .needsProvider)
        XCTAssertEqual(none.sessionInsightsModel, .device)
    }

    func testSwitchingBackTakesTheYesBack() {
        var s = settings(.openRouter, model: "a/b")
        let p = s.makeAIProvider()!
        s.chooseSmartSearch(.provider, consent: AIConsent(provider: p.id, destination: p.destination))
        XCTAssertEqual(s.chooseSmartSearch(.device), .applied)
        XCTAssertEqual(s.sessionInsightsModel, .device)
        XCTAssertNil(s.aiConsent, "the old yes must not turn a provider on again by itself")
        XCTAssertEqual(s.chooseSmartSearch(.provider), .askFirst(provider: .openRouter, destination: p.destination))
    }

    func testAnotherProviderNeedsANewYes() {
        var s = settings(.claudeCode)
        let p = s.makeAIProvider()!
        s.chooseSmartSearch(.provider, consent: AIConsent(provider: p.id, destination: p.destination))
        s.setAIProvider(.claudeCode, model: "sonnet")
        XCTAssertNotNil(s.aiConsent, "another model of the same provider and destination keeps the yes")
        s.setAIProvider(.codex)
        XCTAssertNil(s.aiConsent)
        XCTAssertEqual(s.sessionInsightsModel, .provider)
        XCTAssertTrue(s.smartSearchWaitsForYes, "the worker waits; it never sends to Codex on a yes to Claude Code")
        s.setAIProvider(nil)
        XCTAssertEqual(s.sessionInsightsModel, .device)
    }

    func testEndpointsAndRetryAfter() {
        XCTAssertNotNil(AIEndpoint.parse("http://localhost:11434/v1"))
        XCTAssertNotNil(AIEndpoint.parse(" https://api.example.com/v1 "))
        XCTAssertNil(AIEndpoint.parse("localhost:11434"))
        XCTAssertNil(AIEndpoint.parse("file:///etc/passwd"))
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(AIHTTPResponse(status: 429, body: Data(), headers: ["Retry-After": "7"]).retryAfter(now: now), 7)
        XCTAssertNil(AIHTTPResponse(status: 429, body: Data()).retryAfter(now: now))
        let date = AIHTTPResponse(status: 503, body: Data(), headers: ["retry-after": "Mon, 12 Jan 1970 13:46:50 GMT"])
        XCTAssertEqual(date.retryAfter(now: now) ?? -1, 10, accuracy: 1)
    }
}

extension SmartSearchSettingsTests {
    /// The onboarding step: its button is the yes only when the facts were on screen beside it.
    func testTheOnboardingStepTurnsOnOnlyWithItsButton() {
        var s = AnnotateSettings()
        XCTAssertEqual(s.chooseInOnboarding(nil, agreed: false), .applied)
        XCTAssertEqual(s.sessionInsightsModel, .device)

        let at = UTCStamp("2026-12-17T20:00:00.000Z")!
        XCTAssertEqual(s.chooseInOnboarding(.codex, agreed: false, at: at), .askFirst(provider: .codex, destination: "OpenAI, through Codex"))
        XCTAssertEqual(s.sessionInsightsModel, .device)
        XCTAssertEqual(s.chooseInOnboarding(.codex, agreed: true, at: at), .applied)
        XCTAssertEqual(s.sessionInsightsModel, .provider)
        XCTAssertEqual(s.aiConsent?.scope, .newSessions, "onboarding never sends the sessions that are already there")
        XCTAssertEqual(s.aiConsent?.at, at)

        var r = AnnotateSettings()
        XCTAssertEqual(r.chooseInOnboarding(.openRouter, agreed: true), .needsProvider)
        XCTAssertEqual(r.aiProvider, .openRouter)
        XCTAssertEqual(r.sessionInsightsModel, .device, "no key yet: nothing turns on")
        XCTAssertNil(r.aiConsent)
    }
}
