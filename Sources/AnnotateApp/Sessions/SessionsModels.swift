import AnnotateCore
import AppKit
import AVFoundation
import Observation

/// One row of the library: a session, or a meeting of the calendar that has no recording.
enum LibraryItem: Equatable, Identifiable {
    case session(LibraryHit)
    case invite(CalendarItem)

    var id: String {
        switch self {
        case .session(let hit): return hit.entry.id
        case .invite(let item): return item.id
        }
    }

    var start: UTCStamp {
        switch self {
        case .session(let hit): return hit.entry.startedAt
        case .invite(let item): return item.start
        }
    }
}

/// A day of the library, with its rows.
struct LibraryGroup: Equatable {
    let day: String
    var items: [LibraryItem]
}

/// The library of the window: every session under the root and the meetings of
/// the calendar, searched off the main thread. A newer search drops the result of an older one.
@MainActor
@Observable
final class LibraryModel {
    let library: SessionLibrary
    private(set) var hits: [LibraryHit] = [] {
        didSet { rebuildVisible() }
    }
    private(set) var loaded = false
    /// The row that the arrow keys are on.
    var selection: String?
    /// Counts the lists that the person opened: each one has a scroll place of its own.
    private(set) var listNumber = 0
    /// A hit inside a recording asks the review to start at this position.
    @ObservationIgnored private var pendingSeek: (id: String, ms: Int64)?
    /// A filter of the list, for example after "Show all" in the search panel.
    var query = "" {
        didSet { if query != oldValue { pendingSearch = Task { await search() } } }
    }
    /// The words that the list was searched for instead, when the typed ones match nothing.
    private(set) var corrected: String?
    /// The search of the last query change. The tests wait on it.
    @ObservationIgnored private(set) var pendingSearch: Task<Void, Never>?

    @ObservationIgnored private var generation = 0
    /// The newest read or search whose result shows. An older one never replaces it.
    @ObservationIgnored private var shown = 0
    /// Runs after each refresh, for example to write names.
    @ObservationIgnored var onRefresh: (() -> Void)?
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var timer: Timer?

    /// The sidebar scope and the sort of the list.
    var organizer = LibraryOrganizer() {
        didSet {
            guard organizer != oldValue else { return }
            rebuildVisible()
            startAtTop()
        }
    }
    /// Meetings only: recorded calls and the invites of the calendar.
    var meetingsOnly: Bool {
        didSet {
            guard meetingsOnly != oldValue else { return }
            defaults.set(meetingsOnly, forKey: Self.meetingsKey)
            rebuildVisible()
            startAtTop()
        }
    }
    /// Sessions shorter than this are folded away. 0 shows every one.
    var hideShorterThanMs: Int64 = 0 {
        didSet { if hideShorterThanMs != oldValue { rebuildVisible(); rebuildCounts() } }
    }
    /// The person opened the short clips at the end of the list.
    var showShort = false
    private(set) var pinned: Set<String> {
        didSet { rebuildVisible(); rebuildCounts() }
    }
    /// What the calendar adds: meetings to come, and those that went by with no recording.
    private(set) var upcoming: [CalendarItem] = []
    private(set) var missed: [CalendarItem] = []

    /// The session rows of the list: hits in scope, sorted, without the short clips.
    /// Kept up to date when something changes, so that the views read it without
    /// filtering and sorting at each draw.
    private(set) var visible: [LibraryHit] = []
    /// The short clips of the same scope.
    private(set) var short: [LibraryHit] = []
    /// The rows by day when the list is in time order, else one group.
    private(set) var groups: [LibraryGroup] = []
    /// Meetings to come that fit the filters.
    private(set) var comingUp: [CalendarItem] = []
    private(set) var meetingCount = 0
    /// Sessions per smart scope, and the people and topics of the sidebar, with their counts.
    private(set) var scopeCounts: [LibraryOrganizer.Scope: Int] = [:]
    private(set) var people: [(name: String, count: Int)] = []
    private(set) var topics: [(name: String, count: Int)] = []
    /// The topics that the sidebar shows before "Show all".
    private(set) var pinnedTopics: Set<String>
    @ObservationIgnored private let pins: PinStore
    @ObservationIgnored private let topicPins: PinStore
    @ObservationIgnored private let defaults: UserDefaults
    private static let meetingsKey = "SessionsMeetingsOnly"

    init(library: SessionLibrary, defaults: UserDefaults = .standard) {
        self.library = library
        self.defaults = defaults
        pins = PinStore(defaults: defaults)
        pinned = pins.load()
        topicPins = PinStore(defaults: defaults, key: PinStore.topicsKey)
        pinnedTopics = topicPins.load()
        meetingsOnly = defaults.bool(forKey: Self.meetingsKey)
    }

    var selectedEntry: LibraryEntry? { selection.flatMap(entry) }

    func entry(_ id: String) -> LibraryEntry? {
        hits.first { $0.entry.id == id }?.entry ?? library.entries.first { $0.id == id }
    }

    /// The open action items of every session: the count of "Open items" in the sidebar.
    var openItemTotal: Int { allEntries.reduce(0) { $0 + $1.openItems } }

    /// Every session, for the counts and the people and topics of the sidebar.
    var allEntries: [LibraryEntry] { library.entries }

    func count(_ scope: LibraryOrganizer.Scope) -> Int {
        if let n = scopeCounts[scope] { return n }
        return kept(allEntries).reduce(0) { $0 + (LibraryOrganizer.matches(scope, $1, pinned: pinned) ? 1 : 0) }
    }

    /// True for a clip that the list folds away. The newest session, a pinned one and
    /// the one that is open now always show: nobody should look for what they just recorded.
    private func isShort(_ e: LibraryEntry, newest: String?) -> Bool {
        e.id != newest && !pinned.contains(e.id) && e.isShort(hideShorterThanMs)
    }

    private func kept(_ entries: [LibraryEntry]) -> [LibraryEntry] {
        let newest = entries.first?.id
        return entries.filter { !isShort($0, newest: newest) }
    }

    private func rebuildVisible() {
        let newest = library.entries.first?.id
        let searching = !query.isEmpty
        let scoped = organizer.apply(hits, pinned: pinned, byRelevance: searching)
        // A search finds every session, also a short one: the person asked for the words.
        let all = searching ? scoped : scoped.filter { !isShort($0.entry, newest: newest) }
        let rows = meetingsOnly ? all.filter { $0.entry.isMeeting } : all
        let clips = searching || meetingsOnly ? [] : scoped.filter { isShort($0.entry, newest: newest) }
        if rows != visible { visible = rows }
        if clips != short { short = clips }

        let words = SearchQuery(query)
        func fits(_ item: CalendarItem) -> Bool {
            if case .person(let name) = organizer.scope { if !item.people.contains(where: { $0.shortLabel == name }) { return false } } else if organizer.scope != .all { return false }
            guard searching else { return true }
            let text = ([item.title] + item.people.map { $0.shortLabel + " " + ($0.email ?? "") }).joined(separator: " ")
            return words.terms.isEmpty || words.matches(allIn: text)
        }
        let next = upcoming.filter(fits), past = meetingsOnly ? missed.filter(fits) : []
        if next != comingUp { comingUp = next }
        if meetingCount != all.reduce(0, { $0 + ($1.entry.isMeeting ? 1 : 0) }) + missed.filter(fits).count {
            meetingCount = all.reduce(0) { $0 + ($1.entry.isMeeting ? 1 : 0) } + missed.filter(fits).count
        }

        var items = rows.map(LibraryItem.session)
        let byDay = !searching && (organizer.sort == .newest || organizer.sort == .oldest)
        if !past.isEmpty {
            items += past.map(LibraryItem.invite)
            if organizer.sort == .oldest { items.sort { $0.start < $1.start } } else if organizer.sort == .newest { items.sort { $0.start > $1.start } }
        }
        var out: [LibraryGroup] = []
        if byDay {
            let now = Date()
            for item in items {
                let day = SessionsStyle.day(item.start, now: now)
                if out.last?.day == day { out[out.count - 1].items.append(item) } else { out.append(LibraryGroup(day: day, items: [item])) }
            }
        } else if !items.isEmpty {
            out = [LibraryGroup(day: "", items: items)]
        }
        if out != groups { groups = out }
    }

    private func rebuildCounts() {
        let entries = kept(allEntries), pinned = self.pinned, now = Date(), calendar = Calendar.current
        var counts: [LibraryOrganizer.Scope: Int] = [:]
        for scope in LibraryOrganizer.Scope.smart {
            counts[scope] = entries.reduce(0) {
                $0 + (LibraryOrganizer.matches(scope, $1, pinned: pinned, now: now, calendar: calendar) ? 1 : 0)
            }
        }
        if counts != scopeCounts { scopeCounts = counts }
    }

    private func rebuildSidebarLists() {
        let entries = allEntries
        let p = LibraryOrganizer.people(entries, limit: 24), t = LibraryOrganizer.topics(entries, limit: 24)
        if !p.elementsEqual(people, by: { $0 == $1 }) { people = p }
        if !t.elementsEqual(topics, by: { $0 == $1 }) { topics = t }
    }

    func setAgenda(upcoming: [CalendarItem], missed: [CalendarItem]) {
        guard upcoming != self.upcoming || missed != self.missed else { return }
        self.upcoming = upcoming
        self.missed = missed
        rebuildVisible()
    }

    func invite(_ id: String) -> CalendarItem? { (upcoming + missed).first { $0.id == id } }

    func isPinned(_ id: String) -> Bool { pinned.contains(id) }

    func isPinned(topic: String) -> Bool { pinnedTopics.contains(topic) }

    func togglePin(topic: String) {
        if pinnedTopics.contains(topic) { pinnedTopics.remove(topic) } else { pinnedTopics.insert(topic) }
        topicPins.save(pinnedTopics)
    }

    func togglePin(_ id: String) {
        if pinned.contains(id) { pinned.remove(id) } else { pinned.insert(id) }
        pins.save(pinned)
        keepSelectionVisible()
    }

    /// Clears every filter of the list.
    func showEverything() {
        query = ""
        organizer.scope = .all
        meetingsOnly = false
    }

    /// The ids of the rows, top to bottom, for the arrow keys.
    var rowIds: [String] {
        (meetingsOnly ? comingUp.map(\.id) : []) + groups.flatMap { $0.items.map(\.id) } + (showShort ? short.map(\.entry.id) : [])
    }

    /// Up and down arrows: the next or previous row of the list.
    func move(by delta: Int) {
        let rows = rowIds
        guard !rows.isEmpty else { return }
        let i = rows.firstIndex { $0 == selection }.map { $0 + delta } ?? 0
        let id = rows[min(max(0, i), rows.count - 1)]
        if id != selection { selection = id }
    }

    /// The session before or after `id` in the list, for a step from one open session to the next.
    func neighbour(of id: String, by delta: Int) -> LibraryEntry? {
        guard let i = visible.firstIndex(where: { $0.entry.id == id }), visible.indices.contains(i + delta) else { return nil }
        return visible[i + delta].entry
    }

    /// Another group, order or kind of session is another list. It opens at its first row.
    private func startAtTop() {
        listNumber += 1
        selection = rowIds.first
    }

    /// Keeps the selection when it is still listed, else takes the first row.
    private func keepSelectionVisible() {
        let rows = rowIds
        if let selection, rows.contains(selection) { return }
        if let first = rows.first { selection = first }
    }

    /// Shows what the index file holds, before the first read of the folder.
    func restore() async {
        guard !loaded else { return }
        let library = self.library
        let entries = await Task.detached(priority: .userInitiated) { library.restore() }.value
        guard !loaded, !entries.isEmpty else { return }
        rebuildCounts()
        rebuildSidebarLists()
        apply(library.find(""))
    }

    /// Reads the folder again, then runs the current search.
    func refresh() async {
        let library = self.library
        generation += 1
        let mine = generation
        let q = query
        let result = await Task.detached(priority: .userInitiated) { () -> LibraryResult in
            library.refresh()
            return library.find(q)
        }.value
        // Also when a newer read is under way: the folder was read after the call, so this is news.
        rebuildCounts()
        rebuildSidebarLists()
        if q == query { show(result, of: mine) } else { await search() }
        rebuildVisible()
        onRefresh?()
    }

    private func search() async {
        let library = self.library
        generation += 1
        let mine = generation
        let q = query
        let result = await Task.detached(priority: .userInitiated) { library.find(q) }.value
        if q == query { show(result, of: mine) }
    }

    private func show(_ result: LibraryResult, of number: Int) {
        guard number > shown else { return }
        shown = number
        apply(result)
    }

    private func apply(_ result: LibraryResult) {
        // The poll mostly reads the same folder: an equal result draws nothing.
        if result.hits != hits { hits = result.hits }
        if result.corrected != corrected { corrected = result.corrected }
        loaded = true
        if selection == nil || !rowIds.contains(selection!) { selection = rowIds.first }
    }

    func seekWhenOpen(_ id: String, ms: Int64?) { pendingSeek = ms.map { (id, $0) } }

    func takePendingSeek(for id: String) -> Int64? {
        guard let p = pendingSeek, p.id == id else { return nil }
        pendingSeek = nil
        return p.ms
    }

    /// Watches the root folder for new sessions, and polls the sync state.
    func startWatching() {
        stopWatching()
        try? FileManager.default.createDirectory(at: library.root, withIntermediateDirectories: true)
        let fd = open(library.root.path, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                                   queue: .main)
            source.setEventHandler { [weak self] in
                Task { @MainActor in await self?.refresh() }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            watcher = source
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    func stopWatching() {
        watcher?.cancel()
        watcher = nil
        timer?.invalidate()
        timer = nil
    }
}
