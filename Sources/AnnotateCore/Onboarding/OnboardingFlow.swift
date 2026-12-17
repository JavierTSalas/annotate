import Foundation

/// The onboarding steps, in order. Drawing comes first, because it needs no permission.
public enum OnboardingStep: String, CaseIterable, Codable, Sendable {
    case draw
    case hotkey
    case screenRecording = "screen_recording"
    case microphone
    /// System Audio Recording, so the recording has the other people in the call.
    case systemAudio = "system_audio"
    /// The optional speech model, for better transcripts. Nothing downloads without the click.
    case speech
    /// Automation for the browsers, so each moment saves the page.
    case context
    case drive
    /// Names, summaries and the dictionary: who writes them.
    case searchable
    /// Banners and the sounds, with a preview.
    case notices
    case meetTip = "meet_tip"
    /// "Meet your agent": the demo meeting. The last step, and optional.
    case agent

    /// 1 to `count`.
    public var number: Int { Self.allCases.firstIndex(of: self)! + 1 }
    public static var count: Int { allCases.count }

    public var title: String {
        switch self {
        case .draw: return "Draw something."
        case .hotkey: return "Your hotkey"
        case .screenRecording: return "Allow Screen Recording"
        case .microphone: return "Allow Microphone"
        case .systemAudio: return "Allow System Audio"
        case .speech: return "Better transcripts"
        case .context: return "Save where you were"
        case .drive: return "Connect Google Drive"
        case .searchable: return "Make it searchable"
        case .notices: return "Know when it records"
        case .meetTip: return "One tip for Meet"
        case .agent: return "Meet your agent"
        }
    }

    /// True for the steps that the person can skip.
    public var isOptional: Bool { [.screenRecording, .microphone, .systemAudio, .speech, .context, .drive, .searchable, .notices, .agent].contains(self) }
}

/// What the app knows when it chooses the next step.
public struct OnboardingFacts: Sendable, Equatable {
    public var screenRecordingGranted: Bool
    public var microphoneGranted: Bool
    public var driveConnected: Bool
    /// Every installed browser allows Automation, or moment context is off.
    public var browsersReady: Bool
    /// Annotate heard the sound of the Mac, or system audio recording is off.
    /// macOS has no API that reads this permission, so a heard sound is the proof.
    public var systemAudioReady: Bool
    /// The speech model is on this Mac, or this Mac or the language cannot use it.
    public var speechReady: Bool
    /// The person already said yes or no to banners in macOS.
    public var noticesAnswered: Bool

    public init(screenRecordingGranted: Bool = false, microphoneGranted: Bool = false, driveConnected: Bool = false,
                browsersReady: Bool = false, systemAudioReady: Bool = false, speechReady: Bool = false, noticesAnswered: Bool = false) {
        self.screenRecordingGranted = screenRecordingGranted
        self.microphoneGranted = microphoneGranted
        self.driveConnected = driveConnected
        self.browsersReady = browsersReady
        self.systemAudioReady = systemAudioReady
        self.speechReady = speechReady
        self.noticesAnswered = noticesAnswered
    }
}

/// The onboarding rules, without UI, so the CLI and the tests can drive them.
///
/// - A step whose permission is already granted is passed over, so a
///   returning person does not see it again.
/// - The first step needs one stroke before Next works.
/// - The state goes into `AnnotateSettings`, so the flow resumes at the
///   right step after the app restarts itself for Screen Recording.
public struct OnboardingFlow: Sendable, Equatable {
    public private(set) var step: OnboardingStep
    public private(set) var finished = false
    /// True after the first stroke in the playground.
    public var hasDrawn = false
    public var facts: OnboardingFacts

    public init(start: OnboardingStep = .draw, facts: OnboardingFacts = .init()) {
        self.step = start
        self.facts = facts
    }

    /// The flow for a start of the app: nil when onboarding is complete.
    public static func resume(settings: AnnotateSettings, facts: OnboardingFacts) -> OnboardingFlow? {
        guard !settings.onboardingCompleted else { return nil }
        var flow = OnboardingFlow(start: settings.onboardingStep ?? .draw, facts: facts)
        // A resume after the draw step means the person drew already.
        flow.hasDrawn = flow.step != .draw
        flow.skipSatisfiedSteps()
        return flow
    }

    public var canAdvance: Bool {
        switch step {
        case .draw: return hasDrawn
        default: return true
        }
    }

    /// True when the permission of this step is granted.
    public func isSatisfied(_ s: OnboardingStep) -> Bool {
        switch s {
        case .screenRecording: return facts.screenRecordingGranted
        case .microphone: return facts.microphoneGranted
        case .systemAudio: return facts.systemAudioReady
        case .speech: return facts.speechReady
        case .context: return facts.browsersReady
        case .drive: return facts.driveConnected
        case .notices: return facts.noticesAnswered
        default: return false
        }
    }

    /// Goes to the next step that still needs the person. Returns false when the flow is finished.
    @discardableResult
    public mutating func advance() -> Bool {
        guard canAdvance, !finished else { return !finished }
        guard let i = OnboardingStep.allCases.firstIndex(of: step), i + 1 < OnboardingStep.allCases.count else {
            finished = true
            return false
        }
        step = OnboardingStep.allCases[i + 1]
        skipSatisfiedSteps()
        return true
    }

    /// Goes back one step. Granted steps are passed over in this direction too.
    public mutating func back() {
        var i = OnboardingStep.allCases.firstIndex(of: step)!
        while i > 0 {
            i -= 1
            let candidate = OnboardingStep.allCases[i]
            if !isSatisfied(candidate) { step = candidate; return }
        }
    }

    /// Ends the flow from any step.
    public mutating func finish() { finished = true }

    /// Updates the facts. A newly granted permission on the current step moves the flow on.
    public mutating func update(_ newFacts: OnboardingFacts) {
        facts = newFacts
        if isSatisfied(step) { advance() }
    }

    mutating func skipSatisfiedSteps() {
        while isSatisfied(step) {
            guard let i = OnboardingStep.allCases.firstIndex(of: step), i + 1 < OnboardingStep.allCases.count else { return }
            step = OnboardingStep.allCases[i + 1]
        }
    }

    /// Writes the state that must survive a restart.
    public func save(into settings: inout AnnotateSettings) {
        settings.onboardingCompleted = finished
        settings.onboardingStep = finished ? nil : step
    }
}
