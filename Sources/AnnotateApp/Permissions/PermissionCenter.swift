import AnnotateCore
import AppKit
import AVFoundation
import CoreGraphics
import Observation
import os

enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
    case screenRecording = "screen_recording"
    case microphone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenRecording: return "Screen Recording"
        case .microphone: return "Microphone"
        }
    }

    var purpose: String {
        switch self {
        case .screenRecording: return "Records the screen and the meeting audio. Saves a screenshot for each moment."
        case .microphone: return "Records your voice on its own track."
        }
    }

    var symbol: String {
        switch self {
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .microphone: return "mic"
        }
    }

    /// The pane in System Settings.
    var settingsURL: URL {
        let anchor = self == .screenRecording ? "Privacy_ScreenCapture" : "Privacy_Microphone"
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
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

/// Checks, requests and watches the permissions of Annotate.
///
/// Screen Recording: `CGPreflightScreenCaptureAccess` keeps its first answer
/// until the process restarts. So the watcher also looks at window titles of
/// other apps, which macOS shows only with the grant. When they appear, the
/// status becomes `.needsRestart` and the app can restart itself.
@MainActor @Observable
final class PermissionCenter {
    static let shared = PermissionCenter()

    private(set) var screenRecording: PermissionStatus = .notAsked
    private(set) var microphone: PermissionStatus = .notAsked

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var watchCount = 0
    /// Window titles were visible when watching started. Then only a preflight result counts.
    @ObservationIgnored private var titlesVisibleAtStart = false
    @ObservationIgnored private let log = Logger(subsystem: "com.annotate.app", category: "permissions")

    init() { refresh() }

    func status(_ kind: PermissionKind) -> PermissionStatus {
        kind == .screenRecording ? screenRecording : microphone
    }

    var facts: OnboardingFacts {
        let settings = SettingsStore.shared.settings
        return OnboardingFacts(screenRecordingGranted: screenRecording == .granted,
                               microphoneGranted: microphone == .granted,
                               driveConnected: settings.syncMode != .off,
                               browsersReady: !settings.recordScreenContext || BrowserAutomation.shared.primaryGranted)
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
            log.info("Screen Recording: \(screen.label, privacy: .public)")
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
        }
        refresh()
    }

    func openSystemSettings(_ kind: PermissionKind) {
        NSWorkspace.shared.open(kind.settingsURL)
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
    func relaunch() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let bundle = Bundle.main.bundleURL
        let target: String
        if bundle.pathExtension == "app" {
            target = "/usr/bin/open \(Self.quoted(bundle.path))"
        } else if let exe = Bundle.main.executableURL {
            target = "\(Self.quoted(exe.path)) >/dev/null 2>&1 &"
        } else {
            return
        }
        let script = "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.1; done; \(target)"
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", script]
        do {
            try task.run()
            log.info("Restarting for a permission")
            NSApp.terminate(nil)
        } catch {
            log.error("Restart failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
