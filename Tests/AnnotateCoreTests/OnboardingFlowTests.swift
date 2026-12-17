import XCTest
@testable import AnnotateCore

final class OnboardingFlowTests: XCTestCase {
    func testNineStepsWithDrawingFirst() {
        XCTAssertEqual(OnboardingStep.count, 9)
        XCTAssertEqual(OnboardingStep.allCases.first, .draw)
        XCTAssertEqual(OnboardingStep.systemAudio.number, 5)
        XCTAssertEqual(OnboardingStep.systemAudio.rawValue, "system_audio")
        XCTAssertEqual(OnboardingStep.speech.number, 6)
        XCTAssertTrue(OnboardingStep.speech.isOptional)
        XCTAssertEqual(OnboardingStep.context.number, 7)
        XCTAssertEqual(OnboardingStep.meetTip.number, 9)
        XCTAssertTrue(OnboardingStep.context.isOptional)
        XCTAssertTrue(OnboardingStep.systemAudio.isOptional)
    }

    func testReadyBrowsersPassOverTheContextStep() {
        var flow = OnboardingFlow(start: .microphone,
                                  facts: .init(microphoneGranted: false, browsersReady: true, systemAudioReady: true, speechReady: true))
        flow.advance()
        XCTAssertEqual(flow.step, .drive)
        flow.back()
        XCTAssertEqual(flow.step, .microphone)
    }

    func testSystemAudioComesAfterTheMicrophone() {
        var flow = OnboardingFlow(start: .microphone)
        flow.advance()
        XCTAssertEqual(flow.step, .systemAudio)
        // "Not Now" moves on without the proof.
        flow.advance()
        XCTAssertEqual(flow.step, .speech)
        flow.back()
        XCTAssertEqual(flow.step, .systemAudio)
        // A heard sound on the step moves the flow on.
        flow.update(.init(systemAudioReady: true))
        XCTAssertEqual(flow.step, .speech)
    }

    func testTheSpeechModelIsOfferedOnceAndPassedOverWhenItIsThere() {
        var flow = OnboardingFlow(start: .speech)
        // "Not Now" is a full answer.
        flow.advance()
        XCTAssertEqual(flow.step, .context)
        // A download that ends on a later step changes nothing there.
        flow.update(.init(speechReady: true))
        XCTAssertEqual(flow.step, .context)
        flow.back()
        XCTAssertEqual(flow.step, .systemAudio)
        flow.advance()
        XCTAssertEqual(flow.step, .context)
    }

    func testSystemAudioIsPassedOverWhenItIsOffOrHeard() {
        var flow = OnboardingFlow(start: .microphone, facts: .init(systemAudioReady: true))
        flow.advance()
        XCTAssertEqual(flow.step, .speech)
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
        var flow = OnboardingFlow(start: .hotkey, facts: .init(screenRecordingGranted: true, microphoneGranted: true,
                                                               systemAudioReady: true, speechReady: true))
        flow.advance()
        XCTAssertEqual(flow.step, .context)
        flow.back()
        XCTAssertEqual(flow.step, .hotkey)
    }

    func testAGrantOnTheCurrentStepMovesOn() {
        var flow = OnboardingFlow(start: .microphone)
        flow.update(.init(microphoneGranted: true))
        XCTAssertEqual(flow.step, .systemAudio)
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
