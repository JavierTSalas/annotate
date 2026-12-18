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
    /// The restart did not finish in 3 s, or did not start. The step offers "Restart now".
    private(set) var restartIsSlow = false
    private(set) var driveStatus: String?
    /// True when `driveStatus` says that the sign-in failed.
    private(set) var driveFailed = false
    private(set) var connectingDrive = false

    @ObservationIgnored var onClose: (() -> Void)?
    /// Called after each change of the step.
    @ObservationIgnored var onStep: (() -> Void)?
    @ObservationIgnored private var shownAt = Date()
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var finishing = false
    /// The app quits. Its windows close then, and that is not a "not now" of the person.
    @ObservationIgnored private var quitting = false
    @ObservationIgnored private var settingsObserver: (any NSObjectProtocol)?

    let store = SettingsStore.shared
    let permissions = PermissionCenter.shared
    let speech = SpeechModelCenter.shared

    init(flow: OnboardingFlow) {
        self.flow = flow
        driveFolder = DriveFolderLocator.myDrive()
        canSignIn = GoogleConnect.isAvailable
    }

    var step: OnboardingStep { flow.step }

    func started() {
        shownAt = Date()
        Onboarding.log.notice("Onboarding shown at step \(self.step.rawValue, privacy: .public)")
        persist()
        updateWatching()
        observeSystemSettings()
        if step == .screenRecording { permissions.registerForScreenRecording() }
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

    /// The page is out of view: the main window closed, or onboarding ended. Its watchers stop
    /// and the pen goes off. The step stays in the settings.
    func pageHidden() {
        if watching { permissions.endWatching(); watching = false }
        stopObservingSystemSettings()
        permissions.stopSystemAudioCheck()
        PermissionGuide.close()
        LiveApp.setPen(false)
    }

    /// The main window shows the page again, at the step of before.
    func pageShown() {
        guard !finishing else { return }
        updateWatching()
        observeSystemSettings()
        if step == .drive { refreshDrive() }
    }

    /// The person said "not now". Onboarding does not come back at the next start.
    func windowClosed() {
        pageHidden()
        // A window that the person closed means "not now". Do not show it again at each start.
        // Settings > General > Onboarding shows it again.
        // A quit of the app closes the window too. Then the step stays, and the next start resumes there.
        guard !finishing, !restarting, !quitting else { return }
        store.update {
            $0.onboardingCompleted = true
            $0.onboardingStep = nil
        }
        Onboarding.log.notice("Onboarding closed at step \(self.step.rawValue, privacy: .public)")
    }

    private func stepChanged(from old: OnboardingStep) {
        persist()
        updateWatching()
        // Annotate is in the list of System Settings before the person looks.
        if step == .screenRecording { permissions.registerForScreenRecording() }
        if step == .context { browsers.refresh() }
        if step == .drive { refreshDrive() }
        if old == .systemAudio {
            permissions.stopSystemAudioCheck()
            PermissionGuide.close()
        }
        onStep?()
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
            // A grant can be there before the observation starts. Look one time now.
            // Later, because this runs inside a change of `flow`.
            Task { @MainActor in
                if self.watching { self.permissionsChanged() }
            }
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

    // MARK: System audio

    /// Opens the tap. macOS asks the first time. The bars then show what Annotate hears.
    func allowSystemAudio() { permissions.startSystemAudioCheck() }

    /// Opens System Settings with the guide beside it.
    func openSystemAudioSettings() { PermissionGuide.show(.system(.systemAudio)) }

    /// Annotate heard the Mac. Let the person see the bars, then move on.
    func systemAudioHeard() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1_200))
            if self.step == .systemAudio { self.flow.update(self.permissions.facts) }
        }
    }

    /// The app quits while onboarding shows: an update, a restart of the Mac, or Quit in the menu.
    /// Keeps the step for the next start. Before this, a quit counted as a closed window, and a
    /// person who was in the middle of onboarding did not get it back.
    func appWillQuit() {
        quitting = true
        persist()
    }

    /// The app restarts, for example to run from Applications. Keeps the step for the next start.
    func prepareForRestart() {
        restarting = true
        persist()
    }

    /// System Settings came to the front while a permission step shows. Put the guide beside it.
    private func systemSettingsOpened() {
        guard !PermissionGuide.isVisible else { return }
        switch step {
        case .screenRecording where permissions.screenRecording != .granted:
            PermissionGuide.show(.system(.screenRecording), openSettings: false)
        case .systemAudio where permissions.systemAudio != .heard:
            PermissionGuide.show(.system(.systemAudio), openSettings: false)
        default: break
        }
    }

    private func observeSystemSettings() {
        guard settingsObserver == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        settingsObserver = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                              queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == "com.apple.systempreferences", let self else { return }
            MainActor.assumeIsolated { self.systemSettingsOpened() }
        }
    }

    private func stopObservingSystemSettings() {
        if let settingsObserver { NSWorkspace.shared.notificationCenter.removeObserver(settingsObserver) }
        settingsObserver = nil
    }

    private func restartForScreenRecording() {
        guard !restarting else { return }
        restarting = true
        persist() // Resume at this step. The grant moves the flow past it after the restart.
        Onboarding.log.notice("Screen Recording found at step \(self.step.rawValue, privacy: .public). Annotate restarts.")
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1_200))
            let started = self.permissions.relaunch()
            if !started { Onboarding.log.error("The restart did not start") }
            // Still here after 3 s: the quit is slow. The step offers "Restart now".
            try? await Task.sleep(for: .seconds(started ? 3 : 0))
            self.restartIsSlow = true
        }
    }

    /// "Restart now": starts the new copy and ends this one, also when the quit hangs.
    func restartNow() {
        restarting = true
        persist()
        Onboarding.log.notice("Restart now pressed at step \(self.step.rawValue, privacy: .public)")
        if !permissions.relaunch(force: true) { restartIsSlow = true }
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

    /// `<My Drive>` of Google Drive for desktop, when it is installed.
    private(set) var driveFolder: URL?
    /// True when this build can sign in to Google.
    private(set) var canSignIn = false
    /// The Google sign-in on this Mac.
    private(set) var driveAccount: GoogleConnect.Account?
    @ObservationIgnored private var driveAttempt = 0

    var driveOption: DriveOption {
        DriveOption.choose(account: driveAccount, canSignIn: canSignIn, hasFolder: driveFolder != nil)
    }

    /// True when the sign-in also asks for the calendar.
    var asksForCalendar: Bool { GoogleConnect.wantsCalendar(store.settings) }

    /// Looks again. The step calls it when it shows, and when the person comes back to the app.
    func refreshDrive() {
        driveFolder = DriveFolderLocator.myDrive()
        canSignIn = GoogleConnect.isAvailable
        Task { @MainActor in await self.reloadDriveAccount() }
    }

    /// Reads the saved Google sign-in.
    func reloadDriveAccount() async {
        guard canSignIn else { driveAccount = nil; return }
        guard !connectingDrive else { return }
        let account = await GoogleConnect.account()
        if !connectingDrive { driveAccount = account }
    }

    /// The primary button of the Drive step.
    func connectDrive() {
        switch driveOption {
        case .connected:
            store.update { $0.syncMode = .googleSignIn }
            next()
        case .signIn:
            signInToGoogle()
        case .folder:
            store.update { $0.syncMode = .driveFolder }
            driveStatus = "Sessions copy into your Google Drive folder."
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                if self.step == .drive { self.next() }
            }
        case .localOnly:
            next()
        }
    }

    /// "Not now". A sign-in that is still open in the browser can finish later and turn sync on.
    func skipDrive() {
        driveAttempt += 1
        connectingDrive = false
        driveStatus = nil
        driveFailed = false
        next()
    }

    /// Opens the page of Google Drive for desktop.
    func getDriveForDesktop() {
        NSWorkspace.shared.open(Self.driveDownloadPage)
    }

    static let driveDownloadPage = URL(string: "https://www.google.com/drive/download/")!

    /// Each press opens the consent page again. Only the last attempt changes the window.
    private func signInToGoogle() {
        driveAttempt += 1
        let attempt = driveAttempt
        connectingDrive = true
        driveStatus = "Finish the sign-in in your browser. This window continues by itself."
        driveFailed = false
        let calendar = asksForCalendar
        Task { @MainActor in
            do {
                let account = try await GoogleConnect.signIn(calendar: calendar)
                self.store.update { $0.syncMode = .googleSignIn }
                guard attempt == self.driveAttempt else { return }
                self.driveAccount = account
                self.connectingDrive = false
                self.driveStatus = account.summary
                Onboarding.bringToFront()
                try? await Task.sleep(for: .milliseconds(900))
                if self.step == .drive, attempt == self.driveAttempt { self.next() }
            } catch {
                guard attempt == self.driveAttempt else { return }
                self.connectingDrive = false
                self.driveStatus = "The sign-in did not finish. Try again, or choose Not now."
                self.driveFailed = true
                Onboarding.log.error("Google sign-in failed: \(String(describing: error), privacy: .public)")
            }
        }
    }
}
