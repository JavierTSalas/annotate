import XCTest
@testable import AnnotateCore

final class OnboardingFlowTests: XCTestCase {
    func testSixStepsWithDrawingFirst() {
        XCTAssertEqual(OnboardingStep.allCases.count, 6)
        XCTAssertEqual(OnboardingStep.allCases.first, .draw)
        XCTAssertEqual(OnboardingStep.meetTip.number, 6)
    }

    func testDrawingIsNeededBeforeNext() {
        var flow = OnboardingFlow()
        XCTAssertFalse(flow.canAdvance)
        flow.advance()
        XCTAssertEqual(flow.step, .draw)
        flow.hasDrawn = true
        flow.advance()
        XCTAssertEqual(flow.step, .hotkey)
    }

    func testGrantedStepsArePassedOver() {
        var flow = OnboardingFlow(start: .hotkey, facts: .init(screenRecordingGranted: true, microphoneGranted: true))
        flow.advance()
        XCTAssertEqual(flow.step, .drive)
        flow.back()
        XCTAssertEqual(flow.step, .hotkey)
    }

    func testAGrantOnTheCurrentStepMovesOn() {
        var flow = OnboardingFlow(start: .microphone)
        flow.update(.init(microphoneGranted: true))
        XCTAssertEqual(flow.step, .drive)
    }

    func testTheLastStepFinishes() {
        var flow = OnboardingFlow(start: .meetTip)
        XCTAssertFalse(flow.advance())
        XCTAssertTrue(flow.finished)
        var settings = AnnotateSettings()
        flow.save(into: &settings)
        XCTAssertTrue(settings.onboardingCompleted)
        XCTAssertNil(settings.onboardingStep)
    }

    func testResumeAfterRestart() {
        var settings = AnnotateSettings()
        var flow = OnboardingFlow(start: .screenRecording)
        flow.save(into: &settings)
        XCTAssertEqual(settings.onboardingStep, .screenRecording)

        // The app restarts with the grant. The flow resumes past it.
        let resumed = OnboardingFlow.resume(settings: settings, facts: .init(screenRecordingGranted: true))
        XCTAssertEqual(resumed?.step, .microphone)
        XCTAssertEqual(resumed?.hasDrawn, true)

        settings.onboardingCompleted = true
        XCTAssertNil(OnboardingFlow.resume(settings: settings, facts: .init()))
    }
}
