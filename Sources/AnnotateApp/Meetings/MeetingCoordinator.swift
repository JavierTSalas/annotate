import AnnotateCore
import AnnotateDrive
import AnnotateMeetings
import AppKit

/// Watches for meeting calls and carries out `MeetingAdvisor` actions:
/// offer or start a recording, store the meeting in the session, look up
/// the calendar event, offer to stop at the end of the call, and hand the
/// record off to the invitees.
///
/// The rules are in AnnotateCore and have tests. This type only acts.
@MainActor
final class MeetingCoordinator {
    static private(set) var shared: MeetingCoordinator?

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
        guard settings.meetingRecording != .off, monitorTask == nil else { return }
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
        let known = current.map { $0.isSameMeeting(as: event.meeting) } ?? false
        var merged = known ? current!.filling(from: event.meeting) : event.meeting
        if event.kind == .ended { merged.endedAt = event.meeting.endedAt }
        current = event.kind == .ended ? nil : merged
        let startedFor = recordingFor.map { $0.isSameMeeting(as: merged) } ?? false
        let actions = MeetingAdvisor.actions(for: MeetingEvent(kind: event.kind, meeting: merged, atMs: event.atMs),
                                             policy: settings.meetingRecording,
                                             isRecording: model.session.isRecording,
                                             startedForThisMeeting: startedFor)
        for action in actions { perform(action) }
    }

    private func perform(_ action: MeetingAction) {
        switch action {
        case .offerRecording(let m):
            prompt.show(message: Self.offerText(m), button: "Record") { [weak self] in
                Task { await self?.record(m) }
            }
        case .startRecording(let m):
            Task { await record(m) }
        case .attach(let m):
            if recordingFor.map({ $0.isSameMeeting(as: m) }) ?? false { recordingFor = recordingFor!.filling(from: m) }
            store(m)
        case .offerStop:
            prompt.show(message: "The call ended. Stop recording?", button: "Stop") { [weak self] in
                Task { await self?.stopRecording() }
            }
        case .stopRecording:
            Task { await stopRecording() }
        case .lookUpCalendar(let m):
            lookUp(m)
        }
    }

    static func offerText(_ m: MeetingInfo) -> String {
        "Record \u{201C}\(MeetingAdvisor.sessionTitle(for: m))\u{201D}?"
    }

    private func record(_ meeting: MeetingInfo) async {
        guard let model, !model.session.isRecording else { return }
        prompt.dismiss()
        let facts = current.map { $0.isSameMeeting(as: meeting) ? $0 : meeting } ?? meeting
        onMeetingAudioApps?(AnnotateMeetings.meetingAudioApps(for: facts))
        await model.session.startRecording(title: MeetingAdvisor.sessionTitle(for: facts))
        recordingFor = facts
        store(facts)
    }

    private func stopRecording() async {
        guard let model else { return }
        prompt.dismiss()
        let sessionId = model.session.store?.manifest.id
        let meeting = model.session.store?.manifest.meeting ?? recordingFor
        await model.session.stopRecording()
        recordingFor = nil
        if let sessionId, let meeting { await handOff(sessionId: sessionId, meeting: meeting) }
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
        guard settings.meetingCalendarLookup, let auth = googleAuth() else { return }
        let enricher = GoogleCalendarEnricher(
            accessToken: { try await auth.validAccessToken(requiring: GoogleOAuth.calendarScope) },
            fetch: Self.fetch(auth))
        Task { [weak self] in
            guard let enriched = try? await enricher.enrich(meeting, at: .now()) else { return }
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
        guard settings.syncMode == .googleSignIn, let auth = googleAuth(), await auth.isSignedIn else { return }
        let share = settings.meetingShareWith != .nobody && !meeting.participants.isEmpty
        let link = settings.meetingCalendarLink && meeting.calendarEventId != nil
        guard share || link else { return }
        do {
            let drive = DriveClient(auth: auth)
            let folder = try await drive.sessionFolder(sessionId: sessionId, root: .settingsFile())
            if share {
                let owner = try? await auth.tokens()?.email
                let emails = MeetingHandoff.shareTargets(for: meeting, policy: settings.meetingShareWith,
                                                         ownerEmail: owner)
                if !emails.isEmpty {
                    let refused = try await drive.share(folderId: folder.folderId, emails: emails)
                    for (email, error) in refused { NSLog("Annotate: Drive did not share with \(email): \(error)") }
                }
            }
            if link, let url = URL(string: folder.link) {
                let publisher = GoogleCalendarLinkPublisher(
                    accessToken: { try await auth.validAccessToken(requiring: GoogleOAuth.calendarScope) },
                    fetch: Self.fetch(auth))
                try await publisher.publish(meeting: meeting, folder: url)
            }
        } catch {
            NSLog("Annotate: meeting handoff failed: \(error)")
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
