import Foundation

/// Read and write settings by name, for `annotate settings` and for any
/// layer that edits one value. The names are the JSON keys of the file.
extension AnnotateSettings {
    public enum Key: String, CaseIterable, Sendable, Codable {
        case expirySeconds = "expiry_seconds"
        case momentGapMs = "moment_gap_ms"
        case hotkey
        case wheelHoldMs = "wheel_hold_ms"
        case inkColor = "ink_color"
        case inkWidth = "ink_width"
        case recordSystemAudio = "record_system_audio"
        case recordMicrophone = "record_microphone"
        case recordScreenContext = "record_screen_context"
        case maxLongEdgePx = "max_long_edge_px"
        case framesPerSecond = "frames_per_second"
        case sessionsRoot = "sessions_root"
        case syncMode = "sync_mode"
        case storageKeepDays = "storage_keep_days"
        case storageAutoOffload = "storage_auto_offload"
        case hideShorterThanSeconds = "hide_shorter_than_seconds"
        case meetingRecording = "meeting_recording"
        case meetingCalendarLookup = "meeting_calendar_lookup"
        case meetingShareWith = "meeting_share_with"
        case meetingCalendarLink = "meeting_calendar_link"
        case transcriptLocale = "transcript_locale"
        case transcribeAfterRecording = "transcribe_after_recording"
        case polishAudio = "polish_audio"
        case speechEngine = "speech_engine"
        case soundCues = "sound_cues"
        case soundVolume = "sound_volume"
        case soundOnMoment = "sound_on_moment"
        case notifyRecording = "notify_recording"
        case notifyTranscript = "notify_transcript"
        case notifyNewWords = "notify_new_words"
        case notifySyncFailure = "notify_sync_failure"
        case systemAudioHeard = "system_audio_heard"
        case onboardingCompleted = "onboarding_completed"
        case onboardingStep = "onboarding_step"
        case sessionInsightsModel = "session_insights_model"
        case aiProvider = "ai_provider"
        case aiModel = "ai_model"
        case aiEndpoint = "ai_endpoint"
        case appearance

        /// One line for `annotate settings show` and `--help`.
        public var help: String {
            switch self {
            case .expirySeconds: return "Seconds from the last stroke to the fade, 0 to 3600. 0 means never."
            case .momentGapMs: return "Pause that closes a moment, 250 to 30000 ms."
            case .hotkey: return "Hotkey chord, for example ctrl+opt+a."
            case .wheelHoldMs: return "Hold time that opens the wheel, 100 to 600 ms."
            case .inkColor: return "Ink color as #RRGGBB."
            case .inkWidth: return "Ink width, 1 to 24. 4 is the standard stroke, which grows with the height of the display."
            case .recordSystemAudio: return "Record system audio (track 1): true or false."
            case .recordMicrophone: return "Record the microphone (track 2): true or false."
            case .recordScreenContext: return "Save the front app, window title and browser address: true or false."
            case .maxLongEdgePx: return "Video long edge cap: 1280, 1920, 2560 or 3840 px."
            case .framesPerSecond: return "Video frame rate: 15, 24, 30 or 60."
            case .sessionsRoot: return "Sessions folder. 'default' means ~/Movies/Annotate."
            case .syncMode: return "off, google_sign_in or drive_folder."
            case .storageKeepDays: return "Days a session stays whole on this Mac, 1 to 3650. Older big files can live only in Drive."
            case .storageAutoOffload: return "Move big files of old sessions to Drive after a verified sync: true or false."
            case .hideShorterThanSeconds: return "The library hides sessions shorter than this, in seconds, 0 to 600. 0 shows every one."
            case .meetingRecording: return "When a call starts: off, offer or auto."
            case .meetingCalendarLookup: return "Read the calendar for the meeting title and invitees: true or false."
            case .meetingShareWith: return "Share the session folder at the end of a call: nobody, same_domain or all_invitees."
            case .meetingCalendarLink: return "Add the record link to the calendar event at the end of a call: true or false."
            case .transcriptLocale: return "Transcript language, for example en-US. 'system' means the system language."
            case .transcribeAfterRecording: return "Transcribe when a recording stops: true or false."
            case .polishAudio: return "Clean up the audio when a recording stops (noise, level, loudness; no cuts): true or false."
            case .systemAudioHeard: return "Annotate heard the sound of this Mac, so System Audio Recording works: true or false. Annotate sets it."
            case .onboardingCompleted: return "false shows onboarding at the next start."
            case .speechEngine: return "Speech to text on this Mac: parakeet (when its model is downloaded, else apple) or apple."
            case .soundCues: return "Short sounds when a recording starts and ends: true or false."
            case .soundVolume: return "Loudness of the sounds, 0 to 100."
            case .soundOnMoment: return "A tick when a moment is saved: true or false."
            case .notifyRecording: return "A banner when a recording starts and when it is saved: true or false."
            case .notifyTranscript: return "A banner when the transcript is ready: true or false."
            case .notifyNewWords: return "Name the new dictionary words in a banner: true or false."
            case .notifySyncFailure: return "A banner when a session did not sync: true or false."
            case .onboardingStep: return "The onboarding step to resume after a restart. 'none' clears it."
            case .sessionInsightsModel: return "Smart search, who writes session names, summaries and tags: off, device (private, on this Mac) or provider (the ai_provider; text leaves the Mac only after your yes in the app)."
            case .aiProvider: return "The AI provider of smart search: none, claude_code, codex, openrouter or openai_compatible. A key goes in the Keychain, never here."
            case .aiModel: return "The model of the AI provider, for example haiku or openai/gpt-5-mini. 'default' uses the default of the provider."
            case .aiEndpoint: return "The base URL of an OpenAI-compatible endpoint, for example http://localhost:11434/v1. 'none' clears it."
            case .appearance: return "Window appearance: system, light or dark."
            }
        }
    }

    public struct InvalidValue: Error, Equatable, CustomStringConvertible {
        public var key: Key
        public var value: String
        public var reason: String
        public var description: String { "Invalid value '\(value)' for \(key.rawValue): \(reason)" }
    }

    public static let videoLongEdges = [1_280, 1_920, 2_560, 3_840]
    public static let frameRates = [15, 24, 30, 60]

    /// The value as text. An unset optional prints as `default`, `system` or `none`.
    public func value(for key: Key) -> String {
        switch key {
        case .expirySeconds: return String(expirySeconds)
        case .momentGapMs: return String(momentGapMs)
        case .hotkey: return hotkey
        case .wheelHoldMs: return String(wheelHoldMs)
        case .inkColor: return inkColor
        case .inkWidth: return Self.format(inkWidth)
        case .recordSystemAudio: return String(recordSystemAudio)
        case .recordMicrophone: return String(recordMicrophone)
        case .recordScreenContext: return String(recordScreenContext)
        case .maxLongEdgePx: return String(maxLongEdgePx)
        case .framesPerSecond: return String(framesPerSecond)
        case .sessionsRoot: return sessionsRoot ?? "default"
        case .syncMode: return syncMode.rawValue
        case .storageKeepDays: return String(storageKeepDays)
        case .storageAutoOffload: return String(storageAutoOffload)
        case .hideShorterThanSeconds: return String(hideShorterThanSeconds)
        case .meetingRecording: return meetingRecording.rawValue
        case .meetingCalendarLookup: return String(meetingCalendarLookup)
        case .meetingShareWith: return meetingShareWith.rawValue
        case .meetingCalendarLink: return String(meetingCalendarLink)
        case .transcriptLocale: return transcriptLocale ?? "system"
        case .transcribeAfterRecording: return String(transcribeAfterRecording)
        case .polishAudio: return String(polishAudio)
        case .speechEngine: return speechEngine.rawValue
        case .soundCues: return String(soundCues)
        case .soundVolume: return String(soundVolume)
        case .soundOnMoment: return String(soundOnMoment)
        case .notifyRecording: return String(notifyRecording)
        case .notifyTranscript: return String(notifyTranscript)
        case .notifyNewWords: return String(notifyNewWords)
        case .notifySyncFailure: return String(notifySyncFailure)
        case .systemAudioHeard: return String(systemAudioHeard)
        case .onboardingCompleted: return String(onboardingCompleted)
        case .onboardingStep: return onboardingStep?.rawValue ?? "none"
        case .sessionInsightsModel: return sessionInsightsModel.rawValue
        case .aiProvider: return aiProvider?.rawValue ?? "none"
        case .aiModel: return aiModel ?? "default"
        case .aiEndpoint: return aiEndpoint ?? "none"
        case .appearance: return appearance.rawValue
        }
    }

    /// Parses, validates and stores one value. Throws `InvalidValue` and changes nothing on error.
    public mutating func set(_ key: Key, to text: String) throws {
        let raw = text.trimmingCharacters(in: .whitespaces)
        func fail(_ reason: String) -> InvalidValue { InvalidValue(key: key, value: text, reason: reason) }
        func int(_ range: ClosedRange<Int>) throws -> Int {
            guard let v = Int(raw), range.contains(v) else { throw fail("use a whole number from \(range.lowerBound) to \(range.upperBound)") }
            return v
        }
        func bool() throws -> Bool {
            switch raw.lowercased() {
            case "true", "yes", "on", "1": return true
            case "false", "no", "off", "0": return false
            default: throw fail("use true or false")
            }
        }
        switch key {
        case .expirySeconds: expirySeconds = try int(0...3_600)
        case .momentGapMs: momentGapMs = Int64(try int(250...30_000))
        case .hotkey:
            do { hotkey = try HotkeyChord(parsing: raw).description } catch let e as HotkeyChord.ParseError {
                throw fail(e.description)
            }
        case .wheelHoldMs: wheelHoldMs = try int(100...600)
        case .inkColor:
            guard let hex = Self.normalizedHexColor(raw) else { throw fail("use #RRGGBB, for example #FF5B45") }
            inkColor = hex
        case .inkWidth:
            guard let v = Double(raw), (1...24).contains(v) else { throw fail("use a number from 1 to 24") }
            inkWidth = v
        case .recordSystemAudio: recordSystemAudio = try bool()
        case .recordMicrophone: recordMicrophone = try bool()
        case .recordScreenContext: recordScreenContext = try bool()
        case .maxLongEdgePx:
            guard let v = Int(raw), Self.videoLongEdges.contains(v) else {
                throw fail("use one of \(Self.videoLongEdges.map(String.init).joined(separator: ", "))")
            }
            maxLongEdgePx = v
        case .framesPerSecond:
            guard let v = Int(raw), Self.frameRates.contains(v) else {
                throw fail("use one of \(Self.frameRates.map(String.init).joined(separator: ", "))")
            }
            framesPerSecond = v
        case .sessionsRoot:
            if raw.isEmpty || raw.lowercased() == "default" { sessionsRoot = nil; break }
            guard raw.hasPrefix("/") || raw.hasPrefix("~") else { throw fail("use an absolute path or 'default'") }
            sessionsRoot = raw
        case .syncMode:
            guard let mode = SyncMode(rawValue: raw.lowercased()) else {
                throw fail("use one of \(SyncMode.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            syncMode = mode
        case .storageKeepDays: storageKeepDays = try int(1...3_650)
        case .storageAutoOffload: storageAutoOffload = try bool()
        case .hideShorterThanSeconds: hideShorterThanSeconds = try int(0...600)
        case .meetingRecording:
            guard let p = MeetingRecordingPolicy(rawValue: raw.lowercased()) else { throw fail("use off, offer or auto") }
            meetingRecording = p
        case .meetingCalendarLookup: meetingCalendarLookup = try bool()
        case .meetingShareWith:
            guard let p = MeetingSharePolicy(rawValue: raw.lowercased()) else {
                throw fail("use one of \(MeetingSharePolicy.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            meetingShareWith = p
        case .meetingCalendarLink: meetingCalendarLink = try bool()
        case .transcriptLocale:
            if raw.isEmpty || raw.lowercased() == "system" { transcriptLocale = nil; break }
            guard Self.isLocaleIdentifier(raw) else { throw fail("use a language tag such as en-US, or 'system'") }
            transcriptLocale = raw.replacingOccurrences(of: "_", with: "-")
        case .transcribeAfterRecording: transcribeAfterRecording = try bool()
        case .polishAudio: polishAudio = try bool()
        case .speechEngine:
            guard let engine = SpeechEngine(rawValue: raw.lowercased()) else { throw fail("use apple or parakeet") }
            speechEngine = engine
        case .soundCues: soundCues = try bool()
        case .soundVolume: soundVolume = try int(0...100)
        case .soundOnMoment: soundOnMoment = try bool()
        case .notifyRecording: notifyRecording = try bool()
        case .notifyTranscript: notifyTranscript = try bool()
        case .notifyNewWords: notifyNewWords = try bool()
        case .notifySyncFailure: notifySyncFailure = try bool()
        case .systemAudioHeard: systemAudioHeard = try bool()
        case .onboardingCompleted: onboardingCompleted = try bool()
        case .onboardingStep:
            if raw.isEmpty || raw.lowercased() == "none" { onboardingStep = nil; break }
            guard let step = OnboardingStep(rawValue: raw.lowercased()) else {
                throw fail("use one of \(OnboardingStep.allCases.map(\.rawValue).joined(separator: ", ")) or none")
            }
            onboardingStep = step
        case .sessionInsightsModel:
            if InsightsModel.legacyClaudeModels.contains(raw.lowercased()) {
                // The words of an older version: Claude Code with that model.
                sessionInsightsModel = .provider
                aiProvider = .claudeCode
                aiModel = raw.lowercased()
                break
            }
            guard let model = InsightsModel(rawValue: raw.lowercased()) else {
                throw fail("use one of \(InsightsModel.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            sessionInsightsModel = model
        case .aiProvider:
            if raw.isEmpty || raw.lowercased() == "none" { aiProvider = nil; break }
            guard let id = AIProviderID(rawValue: raw.lowercased()) else {
                throw fail("use none or one of \(AIProviderID.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            aiProvider = id
        case .aiModel:
            if raw.isEmpty || raw.lowercased() == "default" { aiModel = nil; break }
            guard !raw.contains(where: \.isWhitespace), raw.count <= 200 else { throw fail("use a model name without spaces") }
            aiModel = raw
        case .aiEndpoint:
            if raw.isEmpty || raw.lowercased() == "none" { aiEndpoint = nil; break }
            guard AIEndpoint.parse(raw) != nil else { throw fail("use an http or https URL, for example http://localhost:11434/v1") }
            aiEndpoint = raw
        case .appearance:
            guard let mode = Appearance(rawValue: raw.lowercased()) else { throw fail("use system, light or dark") }
            appearance = mode
        }
    }

    /// Puts one value back to its default.
    public mutating func reset(_ key: Key) {
        let d = AnnotateSettings()
        try? set(key, to: d.value(for: key))
    }

    // MARK: Helpers

    /// `#ff5b45`, `FF5B45` and `#F54` give `#FF5B45`. Anything else gives nil.
    public static func normalizedHexColor(_ text: String) -> String? {
        var hex = text.trimmingCharacters(in: .whitespaces).uppercased()
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6 else { return nil }
        return "#" + hex
    }

    /// Red, green and blue from 0 to 1, for a `#RRGGBB` value.
    public static func rgb(fromHex text: String) -> (red: Double, green: Double, blue: Double)? {
        guard let hex = normalizedHexColor(text), let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    public static func hex(red: Double, green: Double, blue: Double) -> String {
        func byte(_ c: Double) -> Int { Int((min(1, max(0, c)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    static func isLocaleIdentifier(_ text: String) -> Bool {
        let parts = text.split(whereSeparator: { $0 == "-" || $0 == "_" })
        guard let lang = parts.first, (2...3).contains(lang.count), lang.allSatisfy({ $0.isLetter }) else { return false }
        return parts.dropFirst().allSatisfy { (2...8).contains($0.count) && $0.allSatisfy { $0.isLetter || $0.isNumber } }
    }

    static func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}
