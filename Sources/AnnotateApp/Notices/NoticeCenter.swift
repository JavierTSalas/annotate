import AnnotateCore
import AppKit
import Observation
import UserNotifications

/// Tells the person what happened: a banner of macOS, or a toast when the window is in front.
///
/// - The words, the buttons and the cue of each notice are in `Notices` (AnnotateCore).
/// - Never more than one banner per event (`NoticeGate`).
/// - Banners have no sound of their own. The cue of the notice plays when the settings allow it.
///   Start and stop are the exception: `SessionHost` plays them around the capture.
/// - Permission is asked only on a click, in onboarding or in Settings, never at a random moment.
/// - In a test, a hand pass or a bare program with no app bundle, macOS is not called:
///   the notices are kept in `sent`.
@MainActor
@Observable
final class NoticeCenter: NSObject {
    static let shared = NoticeCenter()

    enum Permission: Equatable {
        /// Not an app bundle, a test or a hand pass: no banners.
        case unavailable
        case notAsked
        case allowed
        case denied
    }

    private(set) var permission: Permission = .unavailable
    /// True when the person said yes or no to banners in macOS already.
    var isAnswered: Bool { permission == .allowed || permission == .denied }
    /// A notice shown in the window, with its session folder for the buttons.
    struct Toast: Equatable {
        var notice: Notice
        var folder: URL?
    }

    /// The toast in the window, or nil.
    private(set) var toast: Toast?

    /// The notices that passed the gate, newest last, at most 50. The tests read it.
    @ObservationIgnored private(set) var sent: [Notice] = []
    @ObservationIgnored private var gate = NoticeGate()
    @ObservationIgnored private let center: UNUserNotificationCenter?
    @ObservationIgnored private let cues: @MainActor () -> CuePlayer?
    @ObservationIgnored private let settings: @MainActor () -> AnnotateSettings
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    /// True when the Annotate window is the key window of the active app.
    @ObservationIgnored var windowInFront: @MainActor () -> Bool = { NoticeCenter.isWindowInFront() }

    init(environment: [String: String] = ProcessInfo.processInfo.environment, bundle: Bundle = .main,
         cues: @escaping @MainActor () -> CuePlayer? = { CuePlayer.shared },
         settings: @escaping @MainActor () -> AnnotateSettings = { SettingsStore.shared.settings }) {
        // No real banner from a test or a hand pass: the same rule as the sounds.
        let quiet = CuePlayer.silenceReason(environment) != nil
        let isApp = bundle.bundleURL.pathExtension == "app" && bundle.bundleIdentifier != nil
        center = (isApp && !quiet) ? UNUserNotificationCenter.current() : nil
        self.cues = cues
        self.settings = settings
        super.init()
    }

    /// Call once, before the app runs, so that a click on a banner reaches Annotate.
    static func install() {
        shared.connect()
        AppHooks.launchHandlers.append { model in
            CuePlayer.shared.prepare()
            // Off by default: `sound_on_moment`.
            model.session.onMomentSaved = { CuePlayer.shared.play(.moment) }
            words.start()
        }
    }

    /// The watch of new dictionary words. One per app.
    static let words = DictionaryWatch()

    private func connect() {
        guard let center else { return }
        center.delegate = self
        center.setNotificationCategories(Self.categories)
        Task { await refresh() }
    }

    // MARK: Events of a session

    /// A recording started: "Recording · Q4 forecast review".
    func recordingStarted(_ folder: URL?) {
        guard let folder else { return }
        let title = (try? SessionStore.load(folder: folder))?.title
        let afterCrash = SessionCombiner.crashedBefore(folder) != nil
        announce(Notices.recordingStarted(title: title, session: folder.lastPathComponent, afterCrash: afterCrash),
                 folder: folder)
    }

    /// A session ended. Only a session with a recording gets "Saved · 32 min, 4 moments".
    func recordingEnded(_ folder: URL) {
        guard let m = try? SessionStore.load(folder: folder), !m.recordings.isEmpty else { return }
        let recorded = m.recordings.compactMap(\.durationMs).reduce(0, +)
        let ms = recorded > 0 ? recorded : (m.endedAt?.milliseconds(since: m.startedAt) ?? 0)
        // A session that recovery closed is the crashed one itself: no offer.
        let afterCrash = m.combinedFrom == nil && SessionCombiner.crashedBefore(folder) != nil
        announce(Notices.recordingEnded(durationMs: ms, moments: m.moments.count, session: folder.lastPathComponent,
                                        afterCrash: afterCrash),
                 folder: folder)
    }

    /// Annotate repaired a session that a crash cut off: "Recovered after a crash · 12 min saved".
    func recovered(_ folder: URL) {
        guard let m = try? SessionStore.load(folder: folder) else { return }
        let recorded = m.recordings.compactMap(\.durationMs).reduce(0, +)
        let ms = recorded > 0 ? recorded : (m.endedAt?.milliseconds(since: m.startedAt) ?? 0)
        announce(Notices.recovered(durationMs: ms, moments: m.moments.count, session: folder.lastPathComponent), folder: folder)
    }

    /// The transcript and the sync of one session are done, or they failed.
    func workDone(_ outcome: PostSession.Outcome) {
        let session = outcome.folder.lastPathComponent
        if outcome.transcriptSegments != nil {
            let fresh = Self.words.claim(outcome.newWords)
            announce(Notices.transcriptReady(newWords: fresh.count, session: session), folder: outcome.folder)
        }
        // A sync that waits for the Keychain shows its own prompt instead.
        if let error = outcome.syncError, !outcome.needsKeychain {
            announce(Notices.syncFailed(reason: Self.shortReason(error), session: session), folder: outcome.folder)
        }
    }

    /// The first line of an error, at most 80 characters.
    static func shortReason(_ error: String) -> String {
        let first = error.split(separator: "\n").first.map(String.init) ?? error
        return first.count > 80 ? String(first.prefix(79)) + "…" : first
    }

    // MARK: Delivery

    /// Plays the cue of the notice and shows its banner or toast, once.
    func announce(_ notice: Notice, folder: URL? = nil) {
        // Start and stop play around the capture, in `SessionHost`.
        if let cue = notice.cue, notice.kind != .recordingStarted, notice.kind != .recordingEnded {
            cues()?.play(cue)
        }
        let delivery = gate.deliver(notice, settings: settings().notices, windowInFront: windowInFront())
        guard delivery != .none else { return }
        sent.append(notice)
        if sent.count > 50 { sent.removeFirst(sent.count - 50) }
        if delivery == .toast { show(notice, folder: folder) } else { post(notice, folder: folder) }
    }

    private func show(_ notice: Notice, folder: URL?) {
        toast = Toast(notice: notice, folder: folder)
        toastTask?.cancel()
        toastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(notice.actions.isEmpty ? 3 : 6))
            if !Task.isCancelled { self.toast = nil }
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: notice.line, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func closeToast() {
        toastTask?.cancel()
        toast = nil
    }

    private func post(_ notice: Notice, folder: URL?) {
        guard let center, permission != .denied else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = nil
        content.threadIdentifier = notice.kind.rawValue
        content.categoryIdentifier = Self.category(notice.actions)
        content.interruptionLevel = .active
        if let folder { content.userInfo = ["folder": folder.path] }
        let id = notice.eventID.isEmpty ? UUID().uuidString : notice.eventID
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
            if let error { NSLog("Annotate: the banner did not show: \(error)") }
        }
        // The start banner would stay in the first seconds of the video. It goes away soon.
        if notice.kind == .recordingStarted {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                center.removeDeliveredNotifications(withIdentifiers: [id])
            }
        }
    }

    static func isWindowInFront() -> Bool {
        NSApp?.isActive == true && SessionsWindow.shared?.window?.isKeyWindow == true
    }

    // MARK: Permission

    func refresh() async {
        guard let center else { permission = .unavailable; return }
        let status: UNAuthorizationStatus = await withCheckedContinuation { done in
            center.getNotificationSettings { done.resume(returning: $0.authorizationStatus) }
        }
        switch status {
        case .notDetermined: permission = .notAsked
        case .denied: permission = .denied
        default: permission = .allowed
        }
    }

    /// The macOS prompt, on a click in onboarding or Settings. Returns true when banners are allowed.
    @discardableResult
    func requestPermission() async -> Bool {
        guard let center else { return false }
        if permission == .denied {
            openSystemSettings()
            return false
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            center.requestAuthorization(options: [.alert]) { _, _ in done.resume() }
        }
        await refresh()
        return permission == .allowed
    }

    /// System Settings > Notifications > Annotate.
    func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let page = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(page)
        }
    }

    // MARK: Buttons

    /// Each set of buttons that a notice can have.
    static let actionSets: [[NoticeAction]] = [[], [.open], [.open, .showInFinder], [.review], [.combine, .open], [.open, .learnMore], [.learnMore]]

    static func category(_ actions: [NoticeAction]) -> String {
        "annotate." + (actions.isEmpty ? "plain" : actions.map(\.id).joined(separator: "+"))
    }

    static var categories: Set<UNNotificationCategory> {
        Set(actionSets.map { set in
            let actions = set.map {
                UNNotificationAction(identifier: $0.id, title: $0.title, options: $0 == .showInFinder ? [] : [.foreground])
            }
            return UNNotificationCategory(identifier: category(set), actions: actions, intentIdentifiers: [])
        })
    }

    /// What a button does. `action` is the id of a `NoticeAction`, or nil for a click on the banner itself.
    func perform(_ action: String?, folder: URL?) {
        if action == NoticeAction.showInFinder.id {
            if let folder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            return
        }
        NSApp.activate()
        let root = folder?.deletingLastPathComponent() ?? SettingsStore.shared.settings.sessionsRootURL
        SessionsWindow.show(root: root)
        guard let state = SessionsWindow.shared?.state else { return }
        if action == NoticeAction.learnMore.id {
            state.sheet = .crashHelp(folder)
            return
        }
        if action == NoticeAction.review.id, folder == nil {
            state.show(.dictionary)
            return
        }
        guard let folder else { return }
        Task { @MainActor in
            await state.library.refresh()
            if action == NoticeAction.combine.id, let crashed = SessionCombiner.crashedBefore(folder),
               let a = state.library.entry(crashed.lastPathComponent), let b = state.library.entry(folder.lastPathComponent) {
                state.combine([a, b])
                return
            }
            await state.open(id: folder.lastPathComponent)
        }
    }
}

extension NoticeCenter: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.actionIdentifier
        let path = response.notification.request.content.userInfo["folder"] as? String
        guard id != UNNotificationDismissActionIdentifier else { return }
        await MainActor.run {
            let action: String? = id == UNNotificationDefaultActionIdentifier ? nil : id
            self.perform(action, folder: path.map { URL(fileURLWithPath: $0, isDirectory: true) })
        }
    }
}
