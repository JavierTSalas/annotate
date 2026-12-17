import AnnotateCore
import AnnotateDrive
import AnnotateMeetings
import AppKit
import os

/// Watches for meeting calls and carries out `MeetingAdvisor` actions:
/// offer or start a recording, store the meeting in the session, look up
/// the calendar event, offer to stop at the end of the call, and hand the
/// record off to the invitees.
///
/// The rules are in AnnotateCore and have tests. This type only acts.
@MainActor
final class MeetingCoordinator {
    static private(set) var shared: MeetingCoordinator?
    /// One line for each decision. Read with:
    /// `log show --predicate 'subsystem == "com.annotate.app" AND category == "meetings"' --last 1h`
    static let log = Logger(subsystem: "com.annotate.app", category: "meetings")
    private var log: Logger { Self.log }

    /// Call once before launch. The app runs the handler with the wired model.
    static func install() {
        AppHooks.launchHandlers.append { model in
            let coordinator = MeetingCoordinator(model: model)
            shared = coordinator
            coordinator.start()
            SettingsStore.shared.observe { [weak coordinator] old, new in
                guard old.meetingRecording != new.meetingRecording else { return }
                coordinator?.stop()
                coordinator?.start()
            }
        }
    }

    /// Receives the bundle id prefixes for the meeting audio track
    /// (`RecordingSettings.meetingApps`) before a recording starts. Capture
    /// reads the list once at start.
    var onMeetingAudioApps: (([String]) -> Void)?

    private weak var model: AppModel?
    private var monitorTask: Task<Void, Never>?
    /// The call that runs now, with the calendar facts when they arrived.
    private(set) var current: MeetingInfo?
    /// The call that the running recording began for.
    private var recordingFor: MeetingInfo?
    private let prompt = MeetingPromptPanel()

    private var settings: AnnotateSettings { SettingsStore.shared.settings }

    init(model: AppModel) {
        self.model = model
    }

    func start() {
        guard settings.meetingRecording != .off else {
            log.info("monitor off: meeting_recording is off")
            return
        }
        guard monitorTask == nil else { return }
        log.info("monitor on: policy \(self.settings.meetingRecording.rawValue, privacy: .public)")
        let stream = AnnotateMeetings.systemMonitor().events()
        monitorTask = Task { [weak self] in
            for await event in stream { self?.handle(event) }
        }
    }

    func stop() {
        monitorTask?.cancel()
        monitorTask = nil
        prompt.dismiss()
    }

    func handle(_ event: MeetingEvent) {
        guard let model else { return }
        log.info("event \(event.kind.rawValue, privacy: .public): \(event.meeting.providerName, privacy: .public) code \(event.meeting.code ?? "-", privacy: .public) app \(event.meeting.app ?? "-", privacy: .public)")
        let known = current.map { $0.isSameMeeting(as: event.meeting) } ?? false
        var merged = known ? current!.filling(from: event.meeting) : event.meeting
        if event.kind == .ended { merged.endedAt = event.meeting.endedAt }
        current = event.kind == .ended ? nil : merged
        let startedFor = recordingFor.map { $0.isSameMeeting(as: merged) } ?? false
        let actions = MeetingAdvisor.actions(for: MeetingEvent(kind: event.kind, meeting: merged, atMs: event.atMs),
                                             policy: settings.meetingRecording,
                                             isRecording: model.session.isRecording,
                                             startedForThisMeeting: startedFor)
        if actions.isEmpty {
            log.info("no action for \(event.kind.rawValue, privacy: .public) (recording: \(model.session.isRecording, privacy: .public))")
        }
        for action in actions { perform(action) }
    }

    private func perform(_ action: MeetingAction) {
        switch action {
        case .offerRecording(let m):
            log.info("offer shown: record")
            prompt.show(message: Self.offerText(m), button: "Record") { [weak self] in
                Self.log.info("offer accepted: record")
                Task { await self?.record(m, reason: "meeting_offer") }
            }
        case .startRecording(let m):
            log.info("auto record")
            Task { await record(m, reason: "meeting_auto") }
        case .attach(let m):
            if recordingFor.map({ $0.isSameMeeting(as: m) }) ?? false { recordingFor = recordingFor!.filling(from: m) }
            store(m)
        case .offerStop:
            log.info("offer shown: stop")
            prompt.show(message: "The call ended. Stop recording?", button: "Stop") { [weak self] in
                Self.log.info("offer accepted: stop")
                Task { await self?.stopRecording(reason: "meeting_offer") }
            }
        case .stopRecording:
            log.info("auto stop")
            Task { await stopRecording(reason: "meeting_auto") }
        case .lookUpCalendar(let m):
            lookUp(m)
        }
    }

    /// A short reason for the log: `missing scope` for a sign-in that lacks
    /// the Calendar scope, else the error text.
    static func describe(_ error: Error) -> String {
        if let e = error as? DriveError, e.reason == "missing_scope" {
            return "missing Calendar scope (Sessions > Calendar > Connect Google Calendar)"
        }
        if let e = error as? DriveError, e.kind == .auth { return "not signed in to Google" }
        return String(describing: error)
    }

    static func offerText(_ m: MeetingInfo) -> String {
        "Record \u{201C}\(MeetingAdvisor.sessionTitle(for: m))\u{201D}?"
    }

    private func record(_ meeting: MeetingInfo, reason: String) async {
        guard let model, !model.session.isRecording else {
            log.info("record skipped: a recording runs")
            return
        }
        prompt.dismiss()
        let facts = current.map { $0.isSameMeeting(as: meeting) ? $0 : meeting } ?? meeting
        onMeetingAudioApps?(AnnotateMeetings.meetingAudioApps(for: facts))
        await model.session.startRecording(title: MeetingAdvisor.sessionTitle(for: facts))
        recordingFor = facts
        store(facts)
        log.info("recording started (\(reason, privacy: .public)): \(model.session.isRecording ? "running" : "failed", privacy: .public)")
    }

    private func stopRecording(reason: String) async {
        guard let model else { return }
        prompt.dismiss()
        model.session.store?.stopReason = reason
        log.info("recording stopped (\(reason, privacy: .public))")
        let sessionId = model.session.store?.manifest.id
        let meeting = model.session.store?.manifest.meeting ?? recordingFor
        await model.session.stopRecording()
        recordingFor = nil
        if let sessionId, let meeting {
            await handOff(sessionId: sessionId, meeting: meeting)
        } else {
            log.info("handoff skipped: no session or no meeting")
        }
    }

    private func store(_ meeting: MeetingInfo) {
        guard let model, model.session.isRecording, let store = model.session.store else { return }
        let merged = store.manifest.meeting.map { $0.isSameMeeting(as: meeting) ? meeting.filling(from: $0) : meeting }
            ?? meeting
        try? store.setMeeting(merged, atMonotonicMs: MonotonicClock.nowMs())
    }

    // MARK: Google

    /// The Google sign-in of Drive sync, when a client id is set.
    private func googleAuth() -> GoogleAuth? {
        guard let client = DriveSettings.load().oauthClient else { return nil }
        return GoogleAuth(client: client, store: TokenStores.standard())
    }

    private static func fetch(_ auth: GoogleAuth) -> GoogleCalendarEnricher.Fetch {
        { request in
            let response = try await auth.http.send(request)
            return (response.body, response.status)
        }
    }

    private func lookUp(_ meeting: MeetingInfo) {
        guard settings.meetingCalendarLookup else {
            log.info("calendar lookup skipped: meeting_calendar_lookup is off")
            return
        }
        guard let auth = googleAuth() else {
            log.info("calendar lookup skipped: no Google client id")
            return
        }
        let enricher = GoogleCalendarEnricher(
            accessToken: { try await auth.validAccessToken(requiring: GoogleOAuth.calendarScope) },
            fetch: Self.fetch(auth))
        Task { [weak self] in
            let enriched: MeetingInfo
            do {
                enriched = try await enricher.enrich(meeting, at: .now())
            } catch {
                Self.log.info("calendar lookup skipped: \(Self.describe(error), privacy: .public)")
                return
            }
            if enriched.calendarEventId == nil {
                Self.log.info("calendar lookup: no event with this code")
            } else {
                Self.log.info("calendar lookup: event found, \(enriched.participants.count, privacy: .public) invitees")
            }
            guard let self else { return }
            // Calendar facts win over window facts.
            if let current = self.current, current.isSameMeeting(as: enriched) {
                self.current = enriched.filling(from: current)
            }
            let better = self.current ?? enriched
            if self.recordingFor.map({ $0.isSameMeeting(as: better) }) ?? false { self.recordingFor = better }
            self.store(better)
            self.prompt.retitle(message: Self.offerText(better))
        }
    }

    /// Shares the session folder with the invitees and writes the record
    /// link into the calendar event. Needs the Google sign-in of Drive sync.
    func handOff(sessionId: String, meeting: MeetingInfo) async {
        let settings = self.settings
        guard settings.syncMode == .googleSignIn else {
            log.info("handoff skipped: sync mode is \(settings.syncMode.rawValue, privacy: .public), not google_sign_in")
            return
        }
        guard let auth = googleAuth(), await auth.isSignedIn else {
            log.info("handoff skipped: not signed in to Google")
            return
        }
        let share = settings.meetingShareWith != .nobody && !meeting.participants.isEmpty
        let link = settings.meetingCalendarLink && meeting.calendarEventId != nil
        guard share || link else {
            log.info("handoff skipped: no invitees and no calendar event (share_with \(settings.meetingShareWith.rawValue, privacy: .public), calendar_link \(settings.meetingCalendarLink, privacy: .public))")
            return
        }
        do {
            let drive = DriveClient(auth: auth)
            let folder = try await drive.sessionFolder(sessionId: sessionId, root: .settingsFile())
            if share {
                let owner = try? await auth.tokens()?.email
                let emails = MeetingHandoff.shareTargets(for: meeting, policy: settings.meetingShareWith,
                                                         ownerEmail: owner)
                if emails.isEmpty {
                    log.info("share skipped: no invitee matches share_with \(settings.meetingShareWith.rawValue, privacy: .public)")
                } else {
                    let refused = try await drive.share(folderId: folder.folderId, emails: emails)
                    log.info("shared with \(emails.count - refused.count, privacy: .public) of \(emails.count, privacy: .public) invitees")
                    for (email, error) in refused {
                        log.error("Drive did not share with \(email, privacy: .private): \(String(describing: error), privacy: .public)")
                    }
                }
            }
            if link, let url = URL(string: folder.link) {
                let publisher = GoogleCalendarLinkPublisher(
                    accessToken: { try await auth.validAccessToken(requiring: GoogleOAuth.calendarScope) },
                    fetch: Self.fetch(auth))
                try await publisher.publish(meeting: meeting, folder: url)
                log.info("calendar note written")
            } else if settings.meetingCalendarLink {
                log.info("calendar note skipped: no calendar event")
            }
        } catch {
            log.error("handoff failed: \(Self.describe(error), privacy: .public)")
        }
    }
}

/// A small panel at the top-right corner: a message, one button, Dismiss.
/// It does not take focus from the call, and it is not in screen shares or
/// recordings (`sharingType = .none`). It closes by itself after 30 s.
@MainActor
final class MeetingPromptPanel: NSObject {
    private var panel: NSPanel?
    private var label: NSTextField?
    private var action: (@MainActor () -> Void)?
    private var timeout: Task<Void, Never>?

    func show(message: String, button: String, action: @escaping @MainActor () -> Void) {
        dismiss()
        self.action = action
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        let primary = NSButton(title: button, target: self, action: #selector(primaryPressed))
        primary.keyEquivalent = "\r"
        let dismissButton = NSButton(title: "Dismiss", target: self, action: #selector(dismissPressed))
        let stack = NSStackView(views: [label, dismissButton, primary])
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 48),
                            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = stack
        panel.setContentSize(stack.fittingSize)
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameTopLeftPoint(NSPoint(x: f.maxX - panel.frame.width - 16, y: f.maxY - 16))
        }
        panel.orderFrontRegardless()
        self.panel = panel
        self.label = label
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if !Task.isCancelled { self?.dismiss() }
        }
    }

    /// Changes the message of an open prompt, for example when the calendar
    /// title arrives. Does nothing when no prompt is open.
    func retitle(message: String) {
        label?.stringValue = message
    }

    var isShown: Bool { panel != nil }

    func dismiss() {
        timeout?.cancel()
        timeout = nil
        panel?.orderOut(nil)
        panel = nil
        label = nil
        action = nil
    }

    @objc private func primaryPressed() {
        let action = self.action
        dismiss()
        action?()
    }

    @objc private func dismissPressed() {
        dismiss()
    }
}
