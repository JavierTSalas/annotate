import Foundation

/// The user settings of Annotate.
///
/// One JSON file holds them, so the app, the CLI and the tests read the same
/// values. A key that is absent from the file takes its default, so an old
/// file stays valid when a new setting is added.
public struct AnnotateSettings: Codable, Sendable, Equatable {
    public enum SyncMode: String, Codable, Sendable, CaseIterable {
        /// Sessions stay on this Mac.
        case off
        /// Upload with Google sign-in and the Drive API.
        case googleSignIn = "google_sign_in"
        /// Copy the finished session into the Google Drive for desktop folder.
        case driveFolder = "drive_folder"
    }

    /// What turns speech into text. Both run on this Mac.
    public enum SpeechEngine: String, Codable, Sendable, CaseIterable {
        /// The recognizer of macOS.
        case apple
        /// Parakeet Ultra through FluidAudio, when the person has downloaded its model.
        /// Without the model the recognizer of macOS does the work.
        case parakeet
    }

    /// Light or dark windows. `system` follows macOS.
    public enum Appearance: String, Codable, Sendable, CaseIterable {
        case system, light, dark
    }

    /// Seconds from the last stroke to the fade. 0 means never.
    public var expirySeconds: Int = 60
    /// Pause that closes a burst of strokes, in milliseconds.
    public var momentGapMs: Int64 = 2_500
    /// The hotkey chord, for example `ctrl+opt+a`.
    public var hotkey: String = "ctrl+opt+a"
    /// Hold time that opens the wheel, in milliseconds.
    public var wheelHoldMs: Int = 180
    /// Ink color as `#RRGGBB`.
    public var inkColor: String = "#FF5B45"
    /// Ink width, 1 to 24. 4 is the standard stroke: its points grow with the height of the
    /// display (about 4 pt on a laptop, 5 pt on a display 1107 pt high). 8 is twice as wide.
    public var inkWidth: Double = 4
    public var recordSystemAudio: Bool = true
    public var recordMicrophone: Bool = true
    /// Save the front app, window title and browser address with each moment.
    public var recordScreenContext: Bool = true
    /// Cap for the long edge of the video, in pixels.
    public var maxLongEdgePx: Int = 2_560
    public var framesPerSecond: Int = 30
    /// The folder that holds the sessions. Nil means `~/Movies/Annotate`.
    public var sessionsRoot: String?
    public var syncMode: SyncMode = .off
    /// Days that a session stays whole on this Mac. Older recordings and big files can live only in Drive.
    public var storageKeepDays: Int = 30
    /// Move the big files of old sessions to Drive after a verified sync, without asking.
    public var storageAutoOffload: Bool = true
    /// What happens when a meeting call starts: nothing, an offer to record, or a recording.
    public var meetingRecording: MeetingRecordingPolicy = .offer
    /// Look up the calendar event of a meeting, for its title and invitees.
    public var meetingCalendarLookup: Bool = true
    /// Whom the session folder is shared with when a call ends.
    public var meetingShareWith: MeetingSharePolicy = .allInvitees
    /// Add the record link to the calendar event when a call ends.
    public var meetingCalendarLink: Bool = true
    /// BCP 47 locale for the transcript, for example `en-US`. Nil means the system locale.
    public var transcriptLocale: String?
    public var transcribeAfterRecording: Bool = true
    /// Clean up the audio when a recording stops: rumble, steady noise, level
    /// and loudness. Keeps every sample in place, so times do not move.
    public var polishAudio: Bool = true
    public var speechEngine: SpeechEngine = .parakeet
    /// Short sounds when a recording starts and ends.
    public var soundCues: Bool = true
    /// How loud they are, 0 to 100.
    public var soundVolume: Int = 50
    /// Also a tick when a moment is saved.
    public var soundOnMoment: Bool = false
    /// Banners, one switch for each kind. macOS asks for the permission once.
    public var notifyRecording: Bool = true
    public var notifyTranscript: Bool = true
    public var notifyNewWords: Bool = true
    public var notifySyncFailure: Bool = true
    /// Annotate heard the sound of this Mac once, so System Audio Recording is on. macOS has no
    /// call that reads this permission, so the proof is kept over a restart. A recording whose
    /// tap gives only silence sets it back to false.
    public var systemAudioHeard: Bool = false
    public var onboardingCompleted: Bool = false
    /// The onboarding step to resume after the app restarts itself for a permission.
    public var onboardingStep: OnboardingStep?
    /// Smart search: who writes names, summaries, topics and keywords. On by default, with
    /// `device`: the model of macOS, and nothing leaves this Mac.
    public var sessionInsightsModel: InsightsModel = .device
    /// The AI provider for `InsightsModel.provider`. Nil: none picked yet. No provider is a default.
    public var aiProvider: AIProviderID?
    /// The model of `aiProvider`. Nil: the default of the provider, where it has one.
    public var aiModel: String?
    /// The base URL of an OpenAI-compatible endpoint, for example `http://localhost:11434/v1`.
    public var aiEndpoint: String?
    /// The yes of the person to a provider that sends text off this Mac. Nil means no.
    public var aiConsent: AIConsent?
    /// The library hides sessions shorter than this many seconds. 0 shows every one.
    public var hideShorterThanSeconds: Int = 60
    /// The appearance of the Sessions and Settings windows.
    public var appearance: Appearance = .system

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AnnotateSettings()
        expirySeconds = try c.decodeIfPresent(Int.self, forKey: .expirySeconds) ?? d.expirySeconds
        momentGapMs = try c.decodeIfPresent(Int64.self, forKey: .momentGapMs) ?? d.momentGapMs
        hotkey = try c.decodeIfPresent(String.self, forKey: .hotkey) ?? d.hotkey
        wheelHoldMs = try c.decodeIfPresent(Int.self, forKey: .wheelHoldMs) ?? d.wheelHoldMs
        inkColor = try c.decodeIfPresent(String.self, forKey: .inkColor) ?? d.inkColor
        inkWidth = try c.decodeIfPresent(Double.self, forKey: .inkWidth) ?? d.inkWidth
        recordSystemAudio = try c.decodeIfPresent(Bool.self, forKey: .recordSystemAudio) ?? d.recordSystemAudio
        recordMicrophone = try c.decodeIfPresent(Bool.self, forKey: .recordMicrophone) ?? d.recordMicrophone
        recordScreenContext = try c.decodeIfPresent(Bool.self, forKey: .recordScreenContext)
            ?? d.recordScreenContext
        maxLongEdgePx = try c.decodeIfPresent(Int.self, forKey: .maxLongEdgePx) ?? d.maxLongEdgePx
        framesPerSecond = try c.decodeIfPresent(Int.self, forKey: .framesPerSecond) ?? d.framesPerSecond
        sessionsRoot = try c.decodeIfPresent(String.self, forKey: .sessionsRoot)
        syncMode = try c.decodeIfPresent(SyncMode.self, forKey: .syncMode) ?? d.syncMode
        storageKeepDays = try c.decodeIfPresent(Int.self, forKey: .storageKeepDays) ?? d.storageKeepDays
        storageAutoOffload = try c.decodeIfPresent(Bool.self, forKey: .storageAutoOffload) ?? d.storageAutoOffload
        meetingRecording = (try? c.decodeIfPresent(MeetingRecordingPolicy.self, forKey: .meetingRecording))
            ?? d.meetingRecording
        meetingCalendarLookup = try c.decodeIfPresent(Bool.self, forKey: .meetingCalendarLookup)
            ?? d.meetingCalendarLookup
        meetingShareWith = (try? c.decodeIfPresent(MeetingSharePolicy.self, forKey: .meetingShareWith))
            ?? d.meetingShareWith
        meetingCalendarLink = try c.decodeIfPresent(Bool.self, forKey: .meetingCalendarLink) ?? d.meetingCalendarLink
        transcriptLocale = try c.decodeIfPresent(String.self, forKey: .transcriptLocale)
        transcribeAfterRecording = try c.decodeIfPresent(Bool.self, forKey: .transcribeAfterRecording)
            ?? d.transcribeAfterRecording
        polishAudio = try c.decodeIfPresent(Bool.self, forKey: .polishAudio) ?? d.polishAudio
        speechEngine = (try? c.decodeIfPresent(SpeechEngine.self, forKey: .speechEngine)) ?? d.speechEngine
        soundCues = try c.decodeIfPresent(Bool.self, forKey: .soundCues) ?? d.soundCues
        soundVolume = try c.decodeIfPresent(Int.self, forKey: .soundVolume) ?? d.soundVolume
        soundOnMoment = try c.decodeIfPresent(Bool.self, forKey: .soundOnMoment) ?? d.soundOnMoment
        notifyRecording = try c.decodeIfPresent(Bool.self, forKey: .notifyRecording) ?? d.notifyRecording
        notifyTranscript = try c.decodeIfPresent(Bool.self, forKey: .notifyTranscript) ?? d.notifyTranscript
        notifyNewWords = try c.decodeIfPresent(Bool.self, forKey: .notifyNewWords) ?? d.notifyNewWords
        notifySyncFailure = try c.decodeIfPresent(Bool.self, forKey: .notifySyncFailure) ?? d.notifySyncFailure
        systemAudioHeard = try c.decodeIfPresent(Bool.self, forKey: .systemAudioHeard) ?? d.systemAudioHeard
        onboardingCompleted = try c.decodeIfPresent(Bool.self, forKey: .onboardingCompleted) ?? d.onboardingCompleted
        // An unknown step name from a newer version restarts onboarding at the first step.
        onboardingStep = (try? c.decodeIfPresent(OnboardingStep.self, forKey: .onboardingStep)) ?? nil
        hideShorterThanSeconds = try c.decodeIfPresent(Int.self, forKey: .hideShorterThanSeconds) ?? d.hideShorterThanSeconds
        sessionInsightsModel = (try? c.decodeIfPresent(InsightsModel.self, forKey: .sessionInsightsModel)) ?? d.sessionInsightsModel
        aiProvider = (try? c.decodeIfPresent(AIProviderID.self, forKey: .aiProvider)) ?? nil
        aiModel = (try? c.decodeIfPresent(String.self, forKey: .aiModel)) ?? nil
        aiEndpoint = (try? c.decodeIfPresent(String.self, forKey: .aiEndpoint)) ?? nil
        aiConsent = (try? c.decodeIfPresent(AIConsent.self, forKey: .aiConsent)) ?? nil
        // An older version wrote `haiku` or `sonnet`: Claude Code with that model. The yes of then
        // was given before the new sheet, so it does not carry over: the person sees the facts
        // and says yes again before the first call.
        if let raw = try? c.decodeIfPresent(String.self, forKey: .sessionInsightsModel),
           InsightsModel.legacyClaudeModels.contains(raw), aiProvider == nil {
            aiProvider = .claudeCode
            aiModel = raw
            aiConsent = nil
        }
        appearance = (try? c.decodeIfPresent(Appearance.self, forKey: .appearance)) ?? d.appearance
    }

    // MARK: Derived values

    /// The engine rules that these settings give.
    public func engineConfig(aspect: Double = 1.6) -> AnnotationEngine.Config {
        AnnotationEngine.Config(expiryMs: Int64(max(0, expirySeconds)) * 1000,
                                momentGapMs: max(250, momentGapMs), aspect: aspect)
    }

    /// What stays on this Mac.
    public var storagePolicy: StoragePolicy {
        StoragePolicy(keepDays: max(1, storageKeepDays), autoOffload: storageAutoOffload)
    }

    /// The folder that holds the sessions.
    public var sessionsRootURL: URL {
        // The same variable as the app reads. A test that sets it must never reach the real folder.
        if let path = ProcessInfo.processInfo.environment["ANNOTATE_SESSIONS_ROOT"], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let sessionsRoot, !sessionsRoot.isEmpty {
            return URL(fileURLWithPath: (sessionsRoot as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Movies", isDirectory: true)
            .appendingPathComponent("Annotate", isDirectory: true)
    }

    // MARK: File

    /// `~/Library/Application Support/Annotate` on macOS.
    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("Annotate", isDirectory: true)
    }

    public static var defaultURL: URL {
        supportDirectory.appendingPathComponent("settings.json")
    }

    /// Reads the settings. A missing file gives the defaults.
    public static func load(from url: URL = defaultURL) throws -> AnnotateSettings {
        guard FileManager.default.fileExists(atPath: url.path) else { return AnnotateSettings() }
        return try AnnotateJSON.decoder().decode(AnnotateSettings.self, from: Data(contentsOf: url))
    }

    public func save(to url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AnnotateJSON.encoder().encode(self).write(to: url, options: .atomic)
    }
}
