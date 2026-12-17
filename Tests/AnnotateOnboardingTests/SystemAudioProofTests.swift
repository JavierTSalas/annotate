import AnnotateCore
import XCTest
@testable import AnnotateApp

/// macOS has no call that reads the System Audio Recording permission. Annotate knows it from
/// a sound that it heard, and keeps that in the settings. Without it, each start of the app
/// showed the permission as missing, also to a person who gave it.
///
/// No tap opens here, no sound plays, and each test has its own settings file.
@MainActor
final class SystemAudioProofTests: XCTestCase {
    final class Count: @unchecked Sendable { var value = 0 }
    struct NoTap: Error {}

    private func store(heard: Bool) throws -> SettingsStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-audio-proof-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("settings.json")
        var settings = AnnotateSettings()
        settings.systemAudioHeard = heard
        try settings.save(to: url)
        return SettingsStore(url: url)
    }

    /// A center on its own settings file. Its tap is a fake that counts.
    private func center(_ store: SettingsStore, taps: Count = Count(), opens: Bool = true) -> PermissionCenter {
        let center = PermissionCenter(store: store)
        center.startTap = { _, _ in
            taps.value += 1
            if !opens { throw NoTap() }
        }
        return center
    }

    func testAStartWithTheProofIsReadyAndOpensNoTap() throws {
        let taps = Count()
        let known = center(try store(heard: true), taps: taps)
        XCTAssertEqual(known.systemAudio, .heard)
        XCTAssertEqual(known.systemAudio.label, "Allowed", "Settings > Permissions")
        XCTAssertEqual(known.status(.systemAudio), .granted)
        XCTAssertTrue(known.facts.systemAudioReady)
        XCTAssertFalse(known.isCheckingSystemAudio)
        XCTAssertEqual(taps.value, 0)

        // Onboarding passes the step over, as it does for Screen Recording.
        var facts = known.facts
        (facts.screenRecordingGranted, facts.microphoneGranted) = (true, true)
        var settings = AnnotateSettings()
        settings.onboardingStep = .screenRecording
        XCTAssertEqual(OnboardingFlow.resume(settings: settings, facts: facts)?.step, .speech)
        facts.systemAudioReady = false
        XCTAssertEqual(OnboardingFlow.resume(settings: settings, facts: facts)?.step, .systemAudio)

        let new = center(try store(heard: false))
        XCTAssertEqual(new.systemAudio, .unknown)
        XCTAssertFalse(new.facts.systemAudioReady)
    }

    func testTheFirstSoundIsSavedOnce() throws {
        let store = try store(heard: false)
        let center = center(store)
        let saves = Count()
        store.observe { _, _ in saves.value += 1 }
        center.showSystemAudio(.listening, listeningSince: Date())

        center.noteSystemAudio(level: 0)
        XCTAssertEqual(center.systemAudio, .listening, "exact silence proves nothing")
        XCTAssertFalse(store.settings.systemAudioHeard)

        center.noteSystemAudio(level: 0.2)
        XCTAssertEqual(center.systemAudio, .heard)
        XCTAssertTrue(store.settings.systemAudioHeard)
        XCTAssertTrue(try AnnotateSettings.load(from: store.url).systemAudioHeard, "it is in the file")
        center.noteSystemAudio(level: 0.4)
        center.noteSystemAudio(level: 0)
        XCTAssertEqual(saves.value, 1)

        // The next start of the app reads it.
        XCTAssertEqual(PermissionCenter(store: SettingsStore(url: store.url)).systemAudio, .heard)
    }

    func testARecordingWithASilentTapClearsTheProof() throws {
        let silent = "The system audio tap gave only silence while other apps played sound."
        XCTAssertTrue(AppRecording.tapGaveNoSound(source: "screencapturekit", warnings: [silent]))
        XCTAssertFalse(AppRecording.tapGaveNoSound(source: "tap", warnings: ["The microphone stopped."]))
        XCTAssertFalse(AppRecording.tapGaveNoSound(source: "screencapturekit", warnings: []))
        XCTAssertFalse(AppRecording.tapGaveNoSound(source: nil, warnings: [silent]))

        let store = try store(heard: true)
        let center = center(store)
        center.systemAudioWasLost()
        XCTAssertEqual(center.systemAudio, .unknown)
        XCTAssertFalse(center.facts.systemAudioReady)
        XCTAssertFalse(try AnnotateSettings.load(from: store.url).systemAudioHeard)
        XCTAssertEqual(PermissionCenter(store: SettingsStore(url: store.url)).systemAudio, .unknown)
    }

    func testATapThatDoesNotOpenClearsTheProof() throws {
        let store = try store(heard: true)
        let taps = Count()
        let center = center(store, taps: taps, opens: false)
        XCTAssertFalse(center.openSystemAudioTap())
        XCTAssertEqual(taps.value, 1)
        XCTAssertEqual(center.systemAudio, .failed)
        XCTAssertFalse(center.isCheckingSystemAudio)
        XCTAssertFalse(try AnnotateSettings.load(from: store.url).systemAudioHeard)
    }

    /// A quiet Mac is not a fault. The way to System Settings shows only after 10 s without a sound.
    func testTheHintNamesSystemSettingsOnlyAfterTenSecondsOfSilence() throws {
        let quiet = SystemAudioCopy.Note(text: "Quiet now. Play any sound to check.", isHint: true)
        let settings = SystemAudioCopy.Note(text: "No bars with a sound? Open System Settings.", isHint: true)
        XCTAssertEqual(SystemAudioCopy.note(.listening, silentFor: 0), quiet)
        XCTAssertEqual(SystemAudioCopy.note(.listening, silentFor: 9.9), quiet)
        XCTAssertEqual(SystemAudioCopy.note(.listening, silentFor: 10), settings)
        XCTAssertEqual(SystemAudioCopy.note(.heard, silentFor: 60), SystemAudioCopy.Note(text: "Access works.", isHint: false))
        XCTAssertNil(SystemAudioCopy.note(.unknown, silentFor: 60))
        XCTAssertNil(SystemAudioCopy.note(.failed, silentFor: 60))

        // The same with the clock of the check. No real wait.
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var time = start
        let center = center(try store(heard: false))
        center.now = { time }
        XCTAssertEqual(center.systemAudioSilence(at: start.addingTimeInterval(60)), 0, "it does not listen yet")
        XCTAssertTrue(center.openSystemAudioTap())
        defer { center.stopSystemAudioCheck() }
        XCTAssertEqual(center.systemAudio, .listening)
        XCTAssertEqual(SystemAudioCopy.note(center.systemAudio, silentFor: center.systemAudioSilence(at: start.addingTimeInterval(9))), quiet)

        // The check opens its tap again every 4 s. The silence still counts from the first one.
        time = start.addingTimeInterval(8)
        XCTAssertTrue(center.openSystemAudioTap())
        XCTAssertEqual(center.systemAudioSilence(at: start.addingTimeInterval(12)), 12)
        XCTAssertEqual(SystemAudioCopy.note(center.systemAudio, silentFor: center.systemAudioSilence(at: start.addingTimeInterval(12))), settings)

        center.noteSystemAudio(level: 0.3)
        XCTAssertEqual(center.systemAudioSilence(at: start.addingTimeInterval(30)), 0)
        XCTAssertEqual(SystemAudioCopy.note(center.systemAudio)?.text, "Access works.")
    }
}
