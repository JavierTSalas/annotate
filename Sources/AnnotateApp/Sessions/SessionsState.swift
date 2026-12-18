import AnnotateCapture
import AnnotateCore
import AppKit
import Observation
import SwiftUI

/// What the window shows: the page, the open session, the search panel, and the sheets.
@MainActor
@Observable
final class SessionsState {
    enum Focus: Hashable { case search, transcript }
    enum Page: Hashable {
        case library, calendar, dictionary, storage, search
        case settings(SettingsWindow.Pane)

        static let all: [Page] = [.library, .calendar, .dictionary, .storage, .search] + SettingsWindow.Pane.allCases.map(Page.settings)
    }
    enum Sheet: Identifiable, Hashable {
        case agents
        /// How crash recovery and Combine With work. The folder is a session around a crash, if any.
        case crashHelp(URL?)
        var id: Int { hashValue }
    }

    let library: LibraryModel
    let insights: InsightsWorker
    let calendar: CalendarModel
    let storage: StorageModel
    let dictionary: DictionaryModel
    let settings: SettingsStore
    let search: GlobalSearch
    /// The search page: the same search with every result. Return in the panel opens it.
    let searchPage: GlobalSearch
    /// The agent demo and its guide.
    let demo: DemoCenter
    /// The agents on this Mac and their connection: Settings › Agents and the guide.
    let agentsModel: AgentsModel
    /// "Remove the demo" asks once.
    var confirmRemoveDemo = false
    var page: Page = .library { didSet { pages.show(page, besideRail: !showSidebar) } }
    let pages = PageStack()
    /// False folds the sidebar to a rail of icons.
    var showSidebar = true { didSet { pages.show(page, besideRail: !showSidebar) } }
    var showTranscript = true
    /// The open session. It fills the window.
    private(set) var review: ReviewModel?
    /// A meeting with no recording, opened from the list.
    var invite: CalendarItem?
    private(set) var loadingId: String?
    var focus: Focus?
    var sheet: Sheet?
    /// The guide that shows a new person around. Nil when closed.
    var guide: Guide?
    /// Onboarding, as a page over the whole window. Nil when it does not show.
    var onboarding: OnboardingModel?
    /// The ink tour after onboarding: the sidebar comes in, and the pen writes notes on the window.
    private(set) var inkTour = false
    /// False while the tour waits to bring the sidebar in.
    var tourSidebarIn = true
    /// False draws the end of the tour at once, as with Reduce Motion. For tests.
    var inkTourMoves = true
    /// The open question whether text may leave this Mac. Nothing is sent before the answer.
    var consent: ConsentRequest?
    /// Where the buttons are that the guide points at.
    var guideTargets: [GuideTarget: CGRect] = [:]
    /// A short message at the bottom, for example after a move to the Trash.
    private(set) var toast: Toast?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    struct Toast: Equatable {
        var text: String
        var undo: [TrashedSession] = []
        /// Set after a combine: the combined session, which an undo moves to the Trash first.
        var combined: URL?
    }

    init(library: LibraryModel, settings: SettingsStore = .shared, calendarAccess: (any CalendarAccess)? = GoogleCalendarAccess(),
         storageBackend: (any StorageBackend)? = nil, agendaURL: URL? = nil, background: Bool = true,
         dictionaryStore: DictionaryStore? = nil) {
        self.library = library
        self.settings = settings
        insights = InsightsWorker(library: library, settings: settings)
        insights.enabled = background
        calendar = CalendarModel(library: library, access: calendarAccess, agendaURL: agendaURL)
        storage = StorageModel(backend: storageBackend ?? DriveStorageBackend(settings: settings.settings, root: library.library.root),
                               settings: settings, root: library.library.root)
        // Without a store of its own, only the app reads the real dictionary: a test reads nothing.
        dictionary = DictionaryModel(store: dictionaryStore ?? (background ? DictionaryStore() : nil))
        search = GlobalSearch(library: library)
        searchPage = GlobalSearch(library: library, limit: 50, isPage: true)
        demo = DemoCenter(library: library, dictionary: dictionaryStore ?? (background ? DictionaryStore() : nil))
        agentsModel = AgentsModel()
        library.hideShorterThanMs = Int64(settings.settings.hideShorterThanSeconds) * 1000
        storage.onChange = { [weak self] in self?.filesMoved() }
        library.onRefresh = { [weak self] in self?.refreshed() }
        search.run = { [weak self] in self?.perform($0) }
        searchPage.run = { [weak self] in self?.perform($0) }
        demo.open = { [weak self] id in await self?.open(id: id) }
        demo.refreshLibrary = { [weak self] in await self?.library.refresh() }
        agentsModel.onChange = { [weak self] connected in self?.demo.setConnected(connected) }
        agentsModel.refresh()
    }

    var isSessionOpen: Bool { review != nil }

    /// New names or sync state reach the open review, and the background work starts.
    private func refreshed() {
        demo.sync(entries: library.library.entries)
        insights.kick()
        Task { [dictionary] in await dictionary.refresh() }
        calendar.rejoin()
        PosterStore.shared.warm(library.visible.map(\.entry))
        guard let review, let fresh = library.library.entries.first(where: { $0.id == review.entry.id }), fresh != review.entry else { return }
        // A transcript that landed, or a recording that came back, needs a new read of the files.
        let reload = fresh.hasTranscript != review.entry.hasTranscript || fresh.hasRecording != review.entry.hasRecording
        review.entry = fresh
        if reload { Task { await self.reopen(fresh) } }
    }

    /// Files moved to or from Drive: read the folder and the open session again.
    private func filesMoved() {
        Task {
            await library.refresh()
            if let entry = review?.entry { await reopen(library.entry(entry.id) ?? entry) }
        }
    }

    private func reopen(_ entry: LibraryEntry) async {
        let at = review?.currentMs ?? 0
        await load(entry)
        if at > 0 { review?.seek(toMs: at) }
    }

    // MARK: Open and close

    /// Opens a row of the list: a session, or a meeting of the calendar.
    func open(id: String, atMs ms: Int64? = nil) async {
        if let entry = library.entry(id) {
            library.selection = id
            library.seekWhenOpen(id, ms: ms)
            invite = nil
            await open(entry)
        } else if let item = library.invite(id) {
            library.selection = id
            invite = item
        }
    }

    /// Opens a session over the whole window. What is on screen stays until the next one is ready.
    func open(_ entry: LibraryEntry?) async {
        guard let entry else { return }
        if review?.entry.id == entry.id {
            if let ms = library.takePendingSeek(for: entry.id) { review?.seek(toMs: ms) }
            return
        }
        await load(entry)
        if let ms = library.takePendingSeek(for: entry.id) { review?.seek(toMs: ms) }
    }

    private func load(_ entry: LibraryEntry) async {
        loadingId = entry.id
        let folder = entry.folder
        async let poster = PosterStore.shared.image(entry)
        let loaded = await Task.detached(priority: .userInitiated) { try? SessionReview(folder: folder) }.value
        _ = await poster
        let shots = loaded?.markers.compactMap(\.screenshot) ?? []
        // With no recording, the first drawing is the stage: it is there when the page opens.
        if loaded?.recordingURL == nil, let first = shots.first { _ = await ThumbnailCache.shared.image(first) }
        ThumbnailCache.shared.warm(shots)
        guard loadingId == entry.id else { return }
        loadingId = nil
        review?.close()
        review = loaded.map { ReviewModel(review: $0, entry: entry, stream: storage.stream(entry.folder, $0)) }
        if entry.isDemo == true {
            review?.onShowMoment = { [weak self] in self?.demo.didLook() }
            demo.startWatching()
        } else {
            demo.stopWatchingUnlessRunning()
        }
    }

    /// Back to the list. The row of the session stays selected.
    func closeSession() {
        loadingId = nil
        review?.close()
        review = nil
        focus = nil
        demo.stopWatchingUnlessRunning()
    }

    /// The session before or after the open one.
    func step(_ delta: Int) {
        guard let id = review?.entry.id, let next = library.neighbour(of: id, by: delta) else { return }
        library.selection = next.id
        Task { await open(next) }
    }

    func show(_ page: Page) {
        if review != nil { closeSession() }
        invite = nil
        self.page = page
    }

    /// Picks who writes for smart search, from any screen. A provider that sends text off this
    /// Mac opens the question first, and nothing changes before its button. A provider that is
    /// not set up yet opens its settings.
    func chooseWriter(_ m: InsightsModel) {
        switch insights.setModel(m) {
        case .applied: break
        case .askFirst: consent = insights.consentRequest()
        case .needsProvider: show(.settings(.ai))
        }
    }

    /// Writes one name again. An older session that the yes does not cover asks for itself.
    func writeAgain(_ e: LibraryEntry) {
        if insights.mustAsk(e), let ask = insights.consentRequest(only: e) { consent = ask } else { insights.redo(e) }
    }

    /// The button in the question. This is the only way from a click to text that leaves this Mac.
    /// The yes names the provider and destination that the sheet showed; if the settings changed
    /// since, it covers nothing and nothing is sent.
    func agree(_ request: ConsentRequest, scope: AIConsent.Scope) {
        consent = nil
        if let e = request.only {
            insights.redo(e, once: AIConsent(provider: request.provider.rawValue, destination: request.destination, scope: .allSessions))
        } else {
            insights.setModel(.provider, consent: AIConsent(provider: request.provider.rawValue, destination: request.destination, scope: scope))
        }
    }

    /// Keeps the text of a session away from AI services, or allows it again.
    func keepFromAI(_ on: Bool, _ e: LibraryEntry) {
        do {
            try insights.keepFromAI(on, e)
            say(on ? "No AI service gets this session" : "AI services may read this session")
        } catch { say("That did not work: \(error.localizedDescription)") }
        Task { await library.refresh() }
    }

    // MARK: The agent demo

    /// "Try the agent demo", from any entry: adds the demo when it is not there, and opens it.
    func startDemo() {
        if review != nil, review?.entry.isDemo != true { closeSession() }
        if page != .library { page = .library }
        demo.start()
    }

    /// Does the work of a button of the agent guide.
    func performGuide(_ action: AgentGuide.Action, step: AgentGuide.Step) {
        switch action.id {
        case .addDemo, .openDemo: startDemo()
        case .connect:
            if let client = AgentClient.allCases.first(where: { $0.label == action.agent }) { agentsModel.askConnect(client) }
            else { show(.settings(.agents)) }
        case .copyConfig: copyToClipboard(agentsModel.snippet(nil))
        case .copyPrompt: demo.copyPrompt()
        case .runForMe:
            let agent = LocalAgent.allCases.first { $0.label == action.agent } ?? agentsModel.runnable.first
            if let agent { demo.run(agent, connector: agentsModel.connector) }
        case .stopRun: demo.stopRun()
        case .skip: demo.skip(step)
        case .recordMeeting: perform(.record)
        case .removeDemo: confirmRemoveDemo = true
        case .resetDemo: demo.reset()
        }
    }

    /// After the one confirmation: the demo goes to the Trash and the list.
    func removeDemo() {
        confirmRemoveDemo = false
        if review?.entry.isDemo == true { closeSession() }
        demo.remove()
        say("Moved the demo to the Trash")
    }

    func startInkTour() {
        guide = nil
        tourSidebarIn = false
        inkTour = true
    }

    /// Onboarding shows again over the window: the tour waits for its end.
    func stopInkTour() {
        inkTour = false
        tourSidebarIn = true
    }

    /// The tour ends. It stands for the guide of the window, which Settings › General still opens.
    func endInkTour() {
        guard inkTour else { return }
        inkTour = false
        tourSidebarIn = true
        UserDefaults.standard.set(true, forKey: Guide.seenKey)
    }

    func endGuide() {
        guide = nil
        UserDefaults.standard.set(true, forKey: Guide.seenKey)
    }

    /// Picks a sidebar scope and shows the list.
    func show(scope: LibraryOrganizer.Scope) {
        library.query = ""
        library.organizer.scope = scope
        show(.library)
    }

    func openFromCalendar(_ id: String) { Task { await open(id: id) } }

    func openSearch() {
        search.open()
        focus = .search
    }

    func closeSearch() {
        search.close()
        focus = nil
    }

    // MARK: Search results

    private func perform(_ target: GlobalSearch.Target) {
        closeSearch()
        switch target {
        case .session(let id, let ms): Task { await open(id: id, atMs: ms) }
        case .invite(let id): show(.library); Task { await open(id: id) }
        case .person(let name): library.meetingsOnly = false; show(scope: .person(name))
        case .showAll(let query):
            show(.library)
            library.organizer.scope = .all
            library.meetingsOnly = false
            library.query = query
        case .settings(let pane): show(.settings(pane))
        case .action(let action): perform(action)
        case .page(let words):
            searchPage.open(with: words)
            show(.search)
        }
    }

    func perform(_ action: GlobalSearch.Action) {
        switch action {
        case .record: RecordingStatus.shared.toggle?()
        case .calendar: show(.calendar)
        case .dictionary: show(.dictionary)
        case .storage: show(.storage)
        case .agentDemo: demo.open(in: self)
        case .meetings: show(scope: .all); library.meetingsOnly = true
        case .light: settings.update { $0.appearance = .light }
        case .dark: settings.update { $0.appearance = .dark }
        case .automatic: settings.update { $0.appearance = .system }
        case .connectAgent: sheet = .agents
        case .guide: guide = Guide()
        }
    }

    // MARK: Short clips and the Trash

    func setHideShorterThan(_ seconds: Int) {
        settings.update { $0.hideShorterThanSeconds = seconds }
        library.hideShorterThanMs = Int64(seconds) * 1000
    }

    struct TrashedSession: Equatable, Sendable {
        var original: URL
        var inTrash: URL
    }

    /// Moves sessions to the Trash of the Mac. Copies in Drive stay. "Undo" puts them back.
    func moveToTrash(_ entries: [LibraryEntry]) {
        let live = RecordingStatus.shared.folder?.lastPathComponent
        let folders = entries.map(\.folder).filter { $0.lastPathComponent != live }
        guard !folders.isEmpty else { return }
        if let open = review?.entry.folder, folders.contains(open) { closeSession() }
        Task {
            let moved = await Task.detached(priority: .userInitiated) { () -> [TrashedSession] in
                folders.compactMap { folder in
                    var out: NSURL?
                    guard (try? FileManager.default.trashItem(at: folder, resultingItemURL: &out)) != nil, let out = out as URL? else { return nil }
                    return TrashedSession(original: folder, inTrash: out)
                }
            }.value
            await library.refresh()
            let n = moved.count
            say(n == 1 ? "Moved 1 session to the Trash" : "Moved \(n) sessions to the Trash", undo: moved)
        }
    }

    func putBack(_ sessions: [TrashedSession], removing combined: URL? = nil) {
        toast = nil
        if let combined, review?.entry.folder == combined { closeSession() }
        Task {
            if let combined { try? FileManager.default.trashItem(at: combined, resultingItemURL: nil) }
            for s in sessions { try? FileManager.default.moveItem(at: s.inTrash, to: s.original) }
            await library.refresh()
        }
    }

    // MARK: Combine

    /// Sessions that `entry` can be combined with, nearest in time first:
    /// finished, on this Mac, not the demo and not the one that records now.
    func combineCandidates(for entry: LibraryEntry, limit: Int = 6) -> [LibraryEntry] {
        guard Self.canCombine(entry) else { return [] }
        return library.allEntries
            .filter { $0.id != entry.id && Self.canCombine($0) }
            .sorted { abs($0.startedAt.milliseconds(since: entry.startedAt)) < abs($1.startedAt.milliseconds(since: entry.startedAt)) }
            .prefix(limit)
            .sorted { $0.startedAt < $1.startedAt }
    }

    private static func canCombine(_ e: LibraryEntry) -> Bool {
        e.isDemo != true && e.endedAt != nil && e.recordingElsewhere != true && !e.isEmpty
            && e.folder.lastPathComponent != RecordingStatus.shared.folder?.lastPathComponent
    }

    /// True while a combine runs. The menu offers no second one meanwhile.
    private(set) var isCombining = false

    /// Combines sessions into one that plays with no gap. The sources go to
    /// the Trash once the combined session is whole. "Undo" brings them back.
    func combine(_ entries: [LibraryEntry]) {
        guard entries.count >= 2, !isCombining else { return }
        let folders = entries.map(\.folder)
        let root = library.library.root
        if let open = review?.entry.folder, folders.contains(open) { closeSession() }
        isCombining = true
        say("Combining \(entries.count) sessions…", sticky: true)
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<SessionCombine.Outcome, Error> in
                do {
                    return .success(try await SessionCombine.run(folders, root: root) { folder in
                        var out: NSURL?
                        try FileManager.default.trashItem(at: folder, resultingItemURL: &out)
                        return (out as URL?) ?? folder
                    })
                } catch { return .failure(error) }
            }.value
            isCombining = false
            await library.refresh()
            switch result {
            case .success(let out):
                let undo = out.putAway.map { TrashedSession(original: $0.original, inTrash: $0.now) }
                say("Combined \(entries.count) sessions", undo: undo, combined: out.folder)
                if out.needsTranscript { PostSession.shared?.sessionEnded(out.folder) }
                await open(id: out.manifest.id)
            case .failure(let error):
                say("Could not combine: \(error)")
            }
        }
    }

    func say(_ text: String, undo: [TrashedSession] = [], combined: URL? = nil, sticky: Bool = false) {
        toast = Toast(text: text, undo: undo, combined: combined)
        toastTask?.cancel()
        toastTask = Task {
            if sticky { return }
            try? await Task.sleep(for: .seconds(undo.isEmpty ? (text.hasPrefix("Could not") ? 6 : 2.2) : 8))
            if !Task.isCancelled { toast = nil }
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// The name that the person types wins over every other one.
    func rename(_ entry: LibraryEntry, to title: String) {
        let folder = entry.folder
        Task {
            await Task.detached(priority: .userInitiated) { _ = try? SessionStore.rename(folder: folder, to: title) }.value
            await library.refresh()
        }
    }
}
