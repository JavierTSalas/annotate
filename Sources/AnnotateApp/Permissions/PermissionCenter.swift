import AnnotateCapture
import AnnotateCore
import AppKit
import AVFoundation
import CoreGraphics
import Observation
import os

enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
    case screenRecording = "screen_recording"
    case microphone
    /// System Audio Recording: the sound of the Mac, from a Core Audio tap.
    case systemAudio = "system_audio"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenRecording: return "Screen Recording"
        case .microphone: return "Microphone"
        case .systemAudio: return "System Audio Recording"
        }
    }

    var purpose: String {
        switch self {
        case .screenRecording: return "Records the screen. Saves a screenshot for each moment."
        case .microphone: return "Records your voice on its own track."
        case .systemAudio: return "Records the sound of your Mac: the other people in the call."
        }
    }

    var symbol: String {
        switch self {
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .microphone: return "mic"
        case .systemAudio: return "speaker.wave.2"
        }
    }

    /// The anchor of the pane in System Settings.
    var settingsAnchor: String {
        switch self {
        case .screenRecording: return "Privacy_ScreenCapture"
        case .microphone: return "Privacy_Microphone"
        case .systemAudio: return "Privacy_AudioCapture"
        }
    }

    /// The pane in System Settings.
    var settingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsAnchor)")!
    }
}

enum PermissionStatus: Equatable, Sendable {
    case granted
    /// macOS has not asked yet.
    case notAsked
    case denied
    /// macOS shows the grant, but this process starts to use it only after a restart.
    case needsRestart

    var label: String {
        switch self {
        case .granted: return "Allowed"
        case .notAsked: return "Not asked"
        case .denied: return "Not allowed"
        case .needsRestart: return "Restart needed"
        }
    }
}

/// What Annotate knows about System Audio Recording.
///
/// macOS has no API that reads this permission. Without it, the tap gives
/// silence and no error. So the only proof is a sound that Annotate heard.
enum SystemAudioState: Equatable, Sendable {
    /// No check ran in this start of the app.
    case unknown
    /// The tap is open. No sound came yet: the Mac is quiet, or access is missing.
    case listening
    /// Annotate heard the Mac. Access works.
    case heard
    /// The tap did not start.
    case failed

    var label: String {
        switch self {
        case .unknown: return "Not checked"
        case .listening: return "Listening…"
        case .heard: return "Allowed"
        case .failed: return "Not available"
        }
    }

    /// The next state for a level from the tap. Exact silence proves nothing.
    func after(level: Double) -> SystemAudioState {
        guard self == .listening else { return self }
        return level > SystemAudioState.audibleLevel ? .heard : .listening
    }

    /// About -60 dBFS. A tap without access gives exact zeros.
    static let audibleLevel: Double = 0.001
}

/// Checks, requests and watches the permissions of Annotate.
///
/// Screen Recording: `CGPreflightScreenCaptureAccess` keeps its first answer
/// until the process restarts. So the watcher also looks at window titles of
/// other apps, which macOS shows only with the grant. When they appear, the
/// status becomes `.needsRestart` and the app can restart itself.
@MainActor @Observable
final class PermissionCenter {
    static let shared = PermissionCenter()

    /// A recording would miss the screen or the voice: Settings shows a dot.
    var needsAttention: Bool { screenRecording != .granted || microphone != .granted }

    private(set) var screenRecording: PermissionStatus = .notAsked
    private(set) var microphone: PermissionStatus = .notAsked
    /// System Audio Recording. See `SystemAudioState`.
    private(set) var systemAudio: SystemAudioState = .unknown
    /// The level of the Mac's sound while a check runs, 0 to 1.
    private(set) var systemAudioLevel: Double = 0
    /// When the check began to listen. Nil when it does not listen.
    private(set) var systemAudioListeningSince: Date?

    @ObservationIgnored private let store: SettingsStore
    /// Opens the tap of a check. A test puts a fake here: no tap opens in a test.
    @ObservationIgnored var startTap: (SystemAudioMeter, @escaping @Sendable (Float) -> Void) throws -> Void = { try $0.start(onLevel: $1) }
    /// The clock of the check. A test sets the time.
    @ObservationIgnored var now: () -> Date = { Date() }

    @ObservationIgnored private var registeredForScreenRecording = false
    /// The helper of a restart, and what it starts. See `relaunch`.
    @ObservationIgnored private var restartHelper: Process?
    @ObservationIgnored private var restartCommand: String?
    @ObservationIgnored private var meter: SystemAudioMeter?
    @ObservationIgnored private var meterTimer: Timer?
    @ObservationIgnored private var meterRestarts = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var watchCount = 0
    /// Window titles were visible when watching started. Then only a preflight result counts.
    @ObservationIgnored private var titlesVisibleAtStart = false
    @ObservationIgnored private let log = Logger(subsystem: "com.annotate.app", category: "permissions")

    init(store: SettingsStore = .shared) {
        self.store = store
        // macOS does not tell if System Audio Recording is on. A sound that Annotate heard is
        // the proof, and the settings keep it: a new start does not ask the person again.
        if store.settings.systemAudioHeard { systemAudio = .heard }
        refresh()
        // `annotate settings set system_audio_heard false` makes the app check again.
        store.observe { [weak self] old, new in
            guard old.systemAudioHeard != new.systemAudioHeard else { return }
            MainActor.assumeIsolated { self?.savedProofChanged(new.systemAudioHeard) }
        }
    }

    func status(_ kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .screenRecording: return screenRecording
        case .microphone: return microphone
        case .systemAudio: return systemAudio == .heard ? .granted : .notAsked
        }
    }

    var facts: OnboardingFacts {
        let settings = store.settings
        return OnboardingFacts(screenRecordingGranted: screenRecording == .granted,
                               microphoneGranted: microphone == .granted,
                               driveConnected: settings.syncMode != .off,
                               browsersReady: !settings.recordScreenContext || BrowserAutomation.shared.primaryGranted,
                               systemAudioReady: !settings.recordSystemAudio || systemAudio == .heard,
                               speechReady: SpeechModelCenter.shared.isReady || !SpeechModelCenter.shared.canRun(locale: settings.transcriptLocale),
                               noticesAnswered: NoticeCenter.shared.isAnswered)
    }

    func refresh() {
        let screen: PermissionStatus
        if CGPreflightScreenCaptureAccess() {
            screen = .granted
        } else if watchCount > 0, !titlesVisibleAtStart, Self.otherWindowTitlesVisible() {
            screen = .needsRestart
        } else {
            screen = screenRecording == .needsRestart ? .needsRestart : .denied
        }
        if screen != screenRecording {
            log.notice("Screen Recording: \(screen.label, privacy: .public)")
            screenRecording = screen
        }

        let mic: PermissionStatus
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: mic = .granted
        case .notDetermined: mic = .notAsked
        default: mic = .denied
        }
        if mic != microphone { microphone = mic }
    }

    /// Asks macOS. When macOS will not show its prompt again, opens System Settings instead.
    func request(_ kind: PermissionKind) async {
        switch kind {
        case .screenRecording:
            // A bare build product has no app for macOS to list. Do not ask for it:
            // the guide says how to get the app.
            guard AppLocation.isBundled else { return PermissionGuide.show(.system(.screenRecording)) }
            // The first call shows the system prompt and adds Annotate to the list.
            // Later calls show nothing. The guide opens the pane each time.
            if !CGRequestScreenCaptureAccess() { PermissionGuide.show(.system(.screenRecording)) }
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else if microphone != .granted {
                PermissionGuide.show(.system(.microphone))
            }
        case .systemAudio:
            startSystemAudioCheck()
        }
        refresh()
    }

    func openSystemSettings(_ kind: PermissionKind) {
        NSWorkspace.shared.open(kind.settingsURL)
    }

    /// Puts Annotate in the Screen Recording list of System Settings, so the
    /// person only turns it on. The first call for an app shows the macOS
    /// prompt; later calls show nothing. Runs one time for each start of the app.
    func registerForScreenRecording() {
        guard !registeredForScreenRecording, AppLocation.isBundled, !CGPreflightScreenCaptureAccess() else { return }
        registeredForScreenRecording = true
        _ = CGRequestScreenCaptureAccess()
        log.notice("Asked macOS to list Annotate for Screen Recording")
    }

    /// A recording did not start. When Screen Recording is missing, shows how to allow it.
    /// - Returns: true when the guide shows.
    @discardableResult
    func recordingWasRefused() -> Bool {
        refresh()
        guard screenRecording != .granted else { return false }
        registerForScreenRecording()
        PermissionGuide.show(.system(.screenRecording))
        return true
    }

    // MARK: System audio

    /// True when this copy of Annotate can ask: macOS needs the usage text of the app bundle.
    static var canAskForSystemAudio: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSAudioCaptureUsageDescription") != nil
    }

    /// Opens the tap. macOS shows its prompt the first time. Then each sound of
    /// the Mac moves `systemAudioLevel`, and the first one sets `.heard`.
    func startSystemAudioCheck() {
        guard meter == nil else { return }
        // Without the usage text macOS stops the process. A bare build product has none.
        guard Self.canAskForSystemAudio else {
            systemAudio = .failed
            PermissionGuide.show(.system(.systemAudio))
            return
        }
        meterRestarts = 0
        guard openSystemAudioTap() else { return }
        // A tap that opened before the grant can stay silent. Open a new one
        // every 4 s, for 2 minutes at most, until Annotate hears the Mac.
        let t = Timer(timeInterval: 4, repeats: true) { _ in
            MainActor.assumeIsolated { PermissionCenter.shared.reopenSystemAudioTap() }
        }
        RunLoop.main.add(t, forMode: .common)
        meterTimer = t
    }

    /// Closes the tap. A heard sound stays known until the app quits.
    func stopSystemAudioCheck() {
        meterTimer?.invalidate()
        meterTimer = nil
        meter?.stop()
        meter = nil
        systemAudioLevel = 0
        systemAudioListeningSince = nil
        if systemAudio == .listening { systemAudio = .unknown }
    }

    var isCheckingSystemAudio: Bool { meter != nil }

    /// Sets the state without a tap. For renders and tests only.
    func showSystemAudio(_ state: SystemAudioState, level: Double = 0, listeningSince: Date? = nil) {
        systemAudio = state
        systemAudioLevel = level
        systemAudioListeningSince = state == .listening ? listeningSince : nil
    }

    /// How long the check has listened without a sound, in seconds. 0 when it does not listen.
    func systemAudioSilence(at date: Date) -> TimeInterval {
        guard systemAudio == .listening, let since = systemAudioListeningSince else { return 0 }
        return max(0, date.timeIntervalSince(since))
    }

    /// A recording got only silence from its tap while other apps played, or its tap did not
    /// start. The permission is likely off now, so the saved proof goes: Settings and
    /// onboarding show the check again.
    func systemAudioWasLost() {
        if systemAudio == .heard { systemAudio = .unknown }
        store.update { $0.systemAudioHeard = false }
    }

    /// The settings file changed the saved proof, not this object.
    private func savedProofChanged(_ heard: Bool) {
        if heard, systemAudio == .unknown { systemAudio = .heard }
        if !heard, systemAudio == .heard { systemAudio = .unknown }
    }

    @discardableResult
    func openSystemAudioTap() -> Bool {
        let newMeter = SystemAudioMeter()
        do {
            try startTap(newMeter) { [weak self] level in
                Task { @MainActor in self?.systemAudioLevelChanged(Double(level)) }
            }
            meter = newMeter
            if systemAudio != .heard {
                systemAudio = .listening
                // A tap that opens again keeps the first time: the silence counts from the first one.
                if systemAudioListeningSince == nil { systemAudioListeningSince = now() }
            }
            return true
        } catch {
            meter = nil
            systemAudio = .failed
            systemAudioListeningSince = nil
            store.update { $0.systemAudioHeard = false }
            log.error("System audio check failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    private func reopenSystemAudioTap() {
        guard meter != nil, systemAudio == .listening, meterRestarts < 30 else { return }
        meterRestarts += 1
        meter?.stop()
        meter = nil
        if !openSystemAudioTap() { stopSystemAudioCheck(); systemAudio = .failed }
    }

    private func systemAudioLevelChanged(_ level: Double) {
        guard meter != nil else { return }
        noteSystemAudio(level: level)
    }

    /// A level from the tap. The first sound is the proof of access. It is saved once.
    func noteSystemAudio(level: Double) {
        systemAudioLevel = systemAudioLevel * 0.6 + Self.displayLevel(level) * 0.4
        let next = systemAudio.after(level: level)
        guard next != systemAudio else { return }
        systemAudio = next
        log.info("System audio: \(next.label, privacy: .public)")
        guard next == .heard else { return }
        systemAudioListeningSince = nil
        store.update { $0.systemAudioHeard = true }
    }

    /// A peak of 0 to 1 as a bar height: -50 dB to 0 dB maps to 0 to 1.
    nonisolated static func displayLevel(_ peak: Double) -> Double {
        let db: Double = 20 * log10(max(peak, 1e-6))
        return min(1, max(0, (db + 50) / 50))
    }

    // MARK: Watching

    /// Polls twice a second while someone waits for a grant. Balance each call with `endWatching`.
    func beginWatching() {
        watchCount += 1
        guard timer == nil else { return }
        titlesVisibleAtStart = Self.otherWindowTitlesVisible()
        let t = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { PermissionCenter.shared.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh()
    }

    func endWatching() {
        watchCount = max(0, watchCount - 1)
        guard watchCount == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    /// True when the window list shows a title of another app's window.
    static func otherWindowTitlesVisible() -> Bool {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        let system: Set<String> = ["Window Server", "Dock", "Control Center", "SystemUIServer", "Notification Center"]
        return windows.contains { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32, pid != me,
                  let owner = w[kCGWindowOwnerName as String] as? String, !system.contains(owner),
                  let name = w[kCGWindowName as String] as? String else { return false }
            return !name.isEmpty
        }
    }

    // MARK: Restart

    /// Starts a new copy of Annotate after this one quits, then quits.
    /// - Parameter app: the bundle to start. Nil starts this one again.
    /// - Parameter force: end this process after 2 s also when the quit hangs. Not while a recording runs.
    /// - Returns: false when the helper that starts the new copy did not start. Then nothing quits.
    @discardableResult
    func relaunch(from app: URL? = nil, force: Bool = false) -> Bool {
        guard let start = Self.startCommand(for: app ?? Bundle.main.bundleURL) else {
            log.error("Restart failed: no app to start")
            return false
        }
        return relaunch(command: start, force: force)
    }

    /// Runs `command` after this process ends, then quits. The dev update swaps the app there.
    @discardableResult
    func relaunch(command start: String, force: Bool = false) -> Bool {
        guard startRestartHelper(start: start) else { return false }
        let recording: Bool = LiveApp.model?.session.isRecording ?? false
        if force, !recording { Self.exitIfQuitHangs(after: 2) }
        NSApp.terminate(nil)
        return true
    }

    /// The command that starts a copy of Annotate. Nil when there is nothing to start.
    static func startCommand(for bundle: URL, executable: URL? = Bundle.main.executableURL) -> String? {
        if bundle.pathExtension == "app" { return RestartScript.open(bundle: bundle.path) }
        return executable.map { RestartScript.run(executable: $0.path) }
    }

    /// Starts the helper that opens the new copy when this process ends.
    /// One helper for each start command: a second "Restart Now" must not start a second copy.
    private func startRestartHelper(start: String) -> Bool {
        if let helper = restartHelper, helper.isRunning {
            if restartCommand == start {
                log.notice("Restarting. Helper \(helper.processIdentifier) waits already")
                return true
            }
            // Another target, for example the copy in Applications. The old helper must not start its copy.
            helper.terminate()
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let name = Bundle.main.executableURL?.lastPathComponent ?? "Annotate"
        let script = RestartScript(pid: pid, uid: getuid(), processName: name, start: start)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", script.text]
        do {
            try task.run()
        } catch {
            log.error("Restart failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        guard task.isRunning else {
            log.error("Restart failed: the helper ended at once")
            return false
        }
        restartHelper = task
        restartCommand = start
        log.notice("Restarting. Helper \(task.processIdentifier) waits for \(pid)")
        return true
    }

    /// Ends the process from another thread, in case the quit waits for a stuck task.
    private nonisolated static func exitIfQuitHangs(after seconds: Double) {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) {
            NSLog("Annotate: the quit for a restart did not finish in time. The app ends now.")
            exit(0)
        }
    }
}
