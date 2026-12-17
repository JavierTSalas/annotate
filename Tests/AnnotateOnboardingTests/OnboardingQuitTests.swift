import AnnotateCore
import AppKit
import XCTest
@testable import AnnotateApp

/// A quit of the app is not a "not now" of the person. An update quit Annotate while a person
/// was at step 7, and onboarding was marked as complete: the next start did not show it.
///
/// The settings are the test file of this process. No window opens.
@MainActor
final class OnboardingQuitTests: XCTestCase {
    private let store = SettingsStore.shared
    private var before = AnnotateSettings()

    override func setUp() async throws { before = store.settings }
    override func tearDown() async throws { let old = before; store.update { $0 = old } }

    private func model(at step: OnboardingStep) -> OnboardingModel {
        var flow = OnboardingFlow(start: step)
        flow.hasDrawn = true
        return OnboardingModel(flow: flow)
    }

    func testAQuitKeepsTheStepAndTheNextStartResumesThere() {
        store.update { $0.onboardingCompleted = true; $0.onboardingStep = nil }
        let model = model(at: .context)
        model.appWillQuit()
        // The windows of the app close when it quits.
        model.windowClosed()
        XCTAssertFalse(store.settings.onboardingCompleted)
        XCTAssertEqual(store.settings.onboardingStep, .context)

        // What the next start reads from the file.
        let saved = try? AnnotateSettings.load(from: store.url)
        XCTAssertEqual(saved?.onboardingStep, .context)
        XCTAssertEqual(saved?.onboardingCompleted, false)
        let resumed = OnboardingFlow.resume(settings: store.settings, facts: OnboardingFacts())
        XCTAssertEqual(resumed?.step, .context)
        XCTAssertEqual(resumed?.hasDrawn, true, "the person does not draw again")
    }

    func testAWindowThatThePersonClosesMeansNotNow() {
        store.update { $0.onboardingCompleted = false; $0.onboardingStep = .context }
        model(at: .context).windowClosed()
        XCTAssertTrue(store.settings.onboardingCompleted)
        XCTAssertNil(store.settings.onboardingStep)
        XCTAssertNil(OnboardingFlow.resume(settings: store.settings, facts: OnboardingFacts()))
    }

    func testFinishAndSkipCompleteAlsoWhenTheAppQuitsRightAfter() {
        store.update { $0.onboardingCompleted = false; $0.onboardingStep = .drive }
        let model = model(at: .drive)
        model.finish()
        model.appWillQuit()
        model.windowClosed()
        XCTAssertTrue(store.settings.onboardingCompleted)
        XCTAssertNil(store.settings.onboardingStep)
    }

    /// Onboarding is a page of the main window. A close of that window is not a "not now":
    /// the page waits there at its step, and only Finish and Skip complete it.
    func testAClosedMainWindowKeepsTheStepAndThePage() throws {
        store.update { $0.onboardingCompleted = true; $0.onboardingStep = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-onboarding-close-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let main = SessionsWindow(root: root, syncQueueURL: nil, live: false)
        let model = model(at: .context)
        Onboarding.attach(model, to: main.state)
        model.started()

        main.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        model.pageHidden()
        XCTAssertTrue(main.state.onboarding === model, "the page waits in the window")
        XCTAssertFalse(store.settings.onboardingCompleted)
        XCTAssertEqual(store.settings.onboardingStep, .context)
        XCTAssertEqual(OnboardingFlow.resume(settings: store.settings, facts: OnboardingFacts())?.step, .context)

        // The window opens again: the page goes on, and Skip ends it for good.
        model.pageShown()
        XCTAssertEqual(model.step, .context)
        model.finish()
        XCTAssertTrue(store.settings.onboardingCompleted)
        XCTAssertNil(store.settings.onboardingStep)
    }

    /// "Show again" in Settings starts at the first step, whatever step was saved.
    func testShowAgainStartsAtTheFirstStep() {
        var facts = OnboardingFacts()
        (facts.screenRecordingGranted, facts.microphoneGranted, facts.systemAudioReady) = (true, true, true)
        let again = OnboardingFlow(start: .draw, facts: facts)
        XCTAssertEqual(again.step, .draw)
        XCTAssertEqual(OnboardingStep.draw.number, 1)
    }
}
