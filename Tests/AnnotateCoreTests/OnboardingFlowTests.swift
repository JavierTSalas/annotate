import XCTest
@testable import AnnotateCore

final class OnboardingFlowTests: XCTestCase {
    func testSevenStepsWithDrawingFirst() {
        XCTAssertEqual(OnboardingStep.count, 7)
        XCTAssertEqual(OnboardingStep.allCases.first, .draw)
        XCTAssertEqual(OnboardingStep.context.number, 5)
        XCTAssertEqual(OnboardingStep.meetTip.number, 7)
        XCTAssertTrue(OnboardingStep.context.isOptional)
    }

    func testReadyBrowsersPassOverTheContextStep() {
        var flow = OnboardingFlow(start: .microphone, facts: .init(microphoneGranted: false, browsersReady: true))
        flow.advance()
        XCTAssertEqual(flow.step, .drive)
        flow.back()
        XCTAssertEqual(flow.step, .microphone)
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
        XCTAssertEqual(flow.step, .context)
        flow.back()
        XCTAssertEqual(flow.step, .hotkey)
    }

    func testAGrantOnTheCurrentStepMovesOn() {
        var flow = OnboardingFlow(start: .microphone)
        flow.update(.init(microphoneGranted: true))
        XCTAssertEqual(flow.step, .context)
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
        let flow = OnboardingFlow(start: .screenRecording)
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
