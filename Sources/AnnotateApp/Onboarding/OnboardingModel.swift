import AnnotateCore
import AppKit
import Observation

/// The state of the onboarding window. The rules are in `OnboardingFlow` (AnnotateCore).
@MainActor @Observable
final class OnboardingModel {
    var flow: OnboardingFlow {
        didSet { if flow.step != oldValue.step { stepChanged(from: oldValue.step) } }
    }

    /// Screen Recording was found and the app is about to restart.
    private(set) var restarting = false
    private(set) var driveStatus: String?
    private(set) var connectingDrive = false

    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored private var shownAt = Date()
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var finishing = false

    let store = SettingsStore.shared
    let permissions = PermissionCenter.shared

    init(flow: OnboardingFlow) { self.flow = flow }

    var step: OnboardingStep { flow.step }

    func started() {
        shownAt = Date()
        Onboarding.log.info("Onboarding shown at step \(self.step.rawValue, privacy: .public)")
        persist()
        updateWatching()
    }

    // MARK: Navigation

    func next() {
        if !flow.advance() { finish() }
    }

    func back() { flow.back() }

    func drew() {
        guard !flow.hasDrawn else { return }
        flow.hasDrawn = true
        let ms = Int(Date().timeIntervalSince(shownAt) * 1000)
        Onboarding.log.info("First stroke after \(ms) ms (target < 20000)")
    }

    func finish() {
        guard !finishing else { return }
        finishing = true
        flow.finish()
        persist()
        let ms = Int(Date().timeIntervalSince(shownAt) * 1000)
        Onboarding.log.info("Onboarding complete after \(ms) ms (target < 60000)")
        onClose?()
        Onboarding.onFinish?()
    }

    /// The window closed. The saved step makes onboarding resume at the next start.
    func windowClosed() {
        if watching { permissions.endWatching(); watching = false }
        LiveApp.setPen(false)
        // A closed window means "not now". Do not show it again at each start.
        // Settings > General > Onboarding shows it again.
        guard !finishing, !restarting else { return }
        store.update {
            $0.onboardingCompleted = true
            $0.onboardingStep = nil
        }
        Onboarding.log.info("Onboarding closed at step \(self.step.rawValue, privacy: .public)")
    }

    private func stepChanged(from old: OnboardingStep) {
        persist()
        updateWatching()
        if step == .context { browsers.refresh() }
    }

    private func persist() {
        let flow = self.flow
        store.update { flow.save(into: &$0) }
    }

    // MARK: Permissions

    private func updateWatching() {
        let needs = step == .screenRecording || step == .microphone
        if needs && !watching {
            permissions.beginWatching()
            watching = true
            observePermissions()
        } else if !needs && watching {
            permissions.endWatching()
            watching = false
        }
    }

    /// Reacts to grants while a permission step shows.
    private func observePermissions() {
        withObservationTracking {
            _ = permissions.screenRecording
            _ = permissions.microphone
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.watching else { return }
                self.permissionsChanged()
                self.observePermissions()
            }
        }
    }

    func permissionsChanged() {
        switch step {
        case .screenRecording:
            switch permissions.screenRecording {
            case .granted:
                flow.update(permissions.facts)
            case .needsRestart:
                restartForScreenRecording()
            default: break
            }
        case .microphone:
            if permissions.microphone == .granted {
                // Let the person see the live level before the step moves on.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(900))
                    if self.step == .microphone { self.flow.update(self.permissions.facts) }
                }
            }
        default: break
        }
    }

    func allowScreenRecording() {
        Task { await permissions.request(.screenRecording) }
    }

    func allowMicrophone() {
        Task { await permissions.request(.microphone) }
    }

    private func restartForScreenRecording() {
        guard !restarting else { return }
        restarting = true
        persist() // Resume at this step. The grant moves the flow past it after the restart.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1_200))
            self.permissions.relaunch()
        }
    }

    // MARK: Browsers

    let browsers = BrowserAutomation.shared

    func allowBrowsers() {
        Task { @MainActor in
            await browsers.request(browsers.primaryTargets)
            guard step == .context, browsers.primaryGranted else { return }
            try? await Task.sleep(for: .milliseconds(600))
            if step == .context { flow.update(permissions.facts) }
        }
    }

    /// Moments keep the app and window title, but not the page.
    func skipBrowsers() { next() }

    // MARK: Drive

    var driveFolder: URL? { DriveFolderLocator.myDrive() }
    var canSignIn: Bool { SettingsWindow.connectGoogleDrive != nil }

    func connectDrive() {
        if let hook = SettingsWindow.connectGoogleDrive {
            connectingDrive = true
            driveStatus = nil
            Task { @MainActor in
                do {
                    let account = try await hook()
                    store.update { $0.syncMode = .googleSignIn }
                    driveStatus = account.map { "Connected as \($0)." } ?? "Connected."
                    try? await Task.sleep(for: .milliseconds(700))
                    connectingDrive = false
                    next()
                } catch {
                    connectingDrive = false
                    driveStatus = "Sign-in did not finish. Try again, or skip."
                }
            }
        } else if driveFolder != nil {
            store.update { $0.syncMode = .driveFolder }
            driveStatus = "Sessions copy into your Google Drive folder."
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                next()
            }
        }
    }
}
