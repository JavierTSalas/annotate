import AnnotateCore
import AppKit
import AVFoundation
import Observation

/// The library of the Sessions window: every session under the root,
/// searched off the main thread. A newer search drops the result of an older one.
@MainActor
@Observable
final class LibraryModel {
    let library: SessionLibrary
    private(set) var hits: [LibraryHit] = [] {
        didSet { rebuildVisible() }
    }
    private(set) var loaded = false
    var selection: String?
    /// A transcript hit asks the review to start at this position.
    @ObservationIgnored private var pendingSeek: (id: String, ms: Int64)?
    /// Changes at each pick, so that a second pick of the same session still seeks.
    private(set) var seekToken = 0
    var query = "" {
        didSet { if query != oldValue { pendingSearch = Task { await search() } } }
    }
    /// The search of the last query change. The tests wait on it.
    @ObservationIgnored private(set) var pendingSearch: Task<Void, Never>?

    @ObservationIgnored private var generation = 0
    /// Runs after each refresh, for example to start insights.
    @ObservationIgnored var onRefresh: (() -> Void)?
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var timer: Timer?

    /// The sidebar scope and the sort of the list.
    var organizer = LibraryOrganizer() {
        didSet {
            guard organizer != oldValue else { return }
            rebuildVisible()
            keepSelectionVisible()
        }
    }
    private(set) var pinned: Set<String> {
        didSet { rebuildVisible(); rebuildCounts() }
    }

    /// The rows of the list: the search hits in the sidebar scope, sorted.
    /// Kept up to date when the hits, the scope, the sort or the pins change,
    /// so that the views read it without filtering and sorting at each draw.
    private(set) var visible: [LibraryHit] = []
    /// The visible rows by day when the list is in time order, else one group.
    private(set) var groups: [LibraryGroup] = []
    /// Sessions per smart scope, and the people and topics of the sidebar, with their counts.
    /// Rebuilt when the folder is read again and when a pin changes.
    private(set) var scopeCounts: [LibraryOrganizer.Scope: Int] = [:]
    private(set) var people: [(name: String, count: Int)] = []
    private(set) var topics: [(name: String, count: Int)] = []
    @ObservationIgnored private let pins: PinStore

    init(library: SessionLibrary, defaults: UserDefaults = .standard) {
        self.library = library
        pins = PinStore(defaults: defaults)
        pinned = pins.load()
    }

    var selectedEntry: LibraryEntry? {
        hits.first { $0.entry.id == selection }?.entry ?? library.entries.first { $0.id == selection }
    }

    /// Every session, for the counts and the people and topics of the sidebar.
    var allEntries: [LibraryEntry] { library.entries }

    func count(_ scope: LibraryOrganizer.Scope) -> Int {
        if let n = scopeCounts[scope] { return n }
        return allEntries.reduce(0) { $0 + (LibraryOrganizer.matches(scope, $1, pinned: pinned) ? 1 : 0) }
    }

    private func rebuildVisible() {
        let rows = organizer.apply(hits, pinned: pinned)
        if rows != visible { visible = rows }
        let byDay = organizer.sort == .newest || organizer.sort == .oldest
        var out: [LibraryGroup] = []
        if byDay {
            let now = Date()
            for hit in rows {
                let day = SessionsStyle.day(hit.entry.startedAt, now: now)
                if out.last?.day == day { out[out.count - 1].hits.append(hit) } else { out.append(LibraryGroup(day: day, hits: [hit])) }
            }
        } else if !rows.isEmpty {
            out = [LibraryGroup(day: "", hits: rows)]
        }
        if out != groups { groups = out }
    }

    private func rebuildCounts() {
        let entries = allEntries, pinned = self.pinned, now = Date(), calendar = Calendar.current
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
        let p = LibraryOrganizer.people(entries), t = LibraryOrganizer.topics(entries)
        if !p.elementsEqual(people, by: { $0 == $1 }) { people = p }
        if !t.elementsEqual(topics, by: { $0 == $1 }) { topics = t }
    }

    func isPinned(_ id: String) -> Bool { pinned.contains(id) }

    func togglePin(_ id: String) {
        if pinned.contains(id) { pinned.remove(id) } else { pinned.insert(id) }
        pins.save(pinned)
        keepSelectionVisible()
    }

    /// Up and down arrows: the next or previous row of the list.
    func move(by delta: Int) {
        let rows = visible
        guard !rows.isEmpty else { return }
        let i = rows.firstIndex { $0.entry.id == selection }.map { $0 + delta } ?? 0
        let hit = rows[min(max(0, i), rows.count - 1)]
        if hit.entry.id != selection { select(hit) }
    }

    /// After a scope change, keep the selection when it is still listed, else take the first row.
    private func keepSelectionVisible() {
        let rows = visible
        if let selection, rows.contains(where: { $0.entry.id == selection }) { return }
        if let first = rows.first { selection = first.entry.id }
    }

    /// Reads the folder again, then runs the current search.
    func refresh() async {
        let library = self.library
        generation += 1
        let mine = generation
        let q = query
        let result = await Task.detached(priority: .userInitiated) { () -> [LibraryHit] in
            library.refresh()
            return library.search(q)
        }.value
        guard mine == generation else { return }
        rebuildCounts()
        rebuildSidebarLists()
        apply(result)
        rebuildVisible()
        onRefresh?()
    }

    private func search() async {
        let library = self.library
        generation += 1
        let mine = generation
        let q = query
        let result = await Task.detached(priority: .userInitiated) { library.search(q) }.value
        guard mine == generation else { return }
        apply(result)
    }

    private func apply(_ result: [LibraryHit]) {
        // The 5 s poll mostly reads the same folder: an equal result draws nothing.
        if result != hits { hits = result }
        loaded = true
        let rows = visible
        if selection == nil || !rows.contains(where: { $0.entry.id == selection }) {
            if query.isEmpty || selection == nil { selection = rows.first?.entry.id }
        }
    }

    func select(_ hit: LibraryHit) {
        selection = hit.entry.id
        pendingSeek = hit.offsetMs.map { (hit.entry.id, $0) }
        seekToken += 1
    }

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

/// A day of the session list, with its rows.
struct LibraryGroup: Equatable {
    let day: String
    var hits: [LibraryHit]
}

/// Playback and the transcript position of one open session.
@MainActor
@Observable
final class ReviewModel {
    let review: SessionReview
    /// The library row: updated when the sync state or the insights change.
    var entry: LibraryEntry
    let player: AVPlayer?
    private(set) var currentMs: Int64 = 0
    private(set) var isPlaying = false
    private(set) var rate: Float = 1
    private(set) var activeLine: Int?
    /// The transcript scrolls with playback until the person scrolls or searches.
    var follow = true
    private(set) var matches: [Int] = []
    private(set) var matchCursor = 0
    var transcriptQuery = "" {
        didSet {
            matches = review.search(transcriptQuery)
            matchCursor = 0
        }
    }

    @ObservationIgnored private var observer: Any?

    static let rates: [Float] = [1, 1.25, 1.5, 1.75, 2]

    init(review: SessionReview, entry: LibraryEntry) {
        self.review = review
        self.entry = entry
        if let url = review.recordingURL {
            let item = AVPlayerItem(url: url)
            let player = AVPlayer(playerItem: item)
            player.actionAtItemEnd = .pause
            self.player = player
        } else {
            player = nil
        }
        observer = player?.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t) }
        }
    }

    /// Stops playback and removes the observer. Call when the view goes away.
    func close() {
        player?.pause()
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
    }

    private func tick(_ t: CMTime) {
        guard t.isNumeric else { return }
        setPosition(Int64((t.seconds * 1000).rounded()))
        isPlaying = (player?.rate ?? 0) > 0
    }

    private func setPosition(_ ms: Int64) {
        currentMs = min(max(0, ms), review.durationMs)
        let line = review.lineIndex(atMs: currentMs)
        if line != activeLine { activeLine = line }
    }

    func seek(toMs ms: Int64, play: Bool = false) {
        setPosition(ms)
        follow = true
        player?.seek(to: CMTime(value: currentMs, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        if play { self.play() }
    }

    func skip(byMs delta: Int64) { seek(toMs: currentMs + delta) }

    func play() {
        guard let player else { return }
        if currentMs >= review.durationMs - 100 { seek(toMs: 0) }
        player.playImmediately(atRate: rate)
        isPlaying = true
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func setRate(_ r: Float) {
        rate = r
        if isPlaying { player?.rate = r }
    }

    /// J K L: back, pause, forward. A second L or J doubles the speed.
    func shuttle(_ key: Character) {
        switch key {
        case "k": pause()
        case "l":
            if isPlaying, let i = Self.rates.firstIndex(of: rate), i + 1 < Self.rates.count { setRate(Self.rates[i + 1]) } else { play() }
        case "j": skip(byMs: -10_000)
        default: break
        }
    }

    /// Jumps to the next search match and returns its line.
    @discardableResult
    func nextMatch(backward: Bool = false) -> Int? {
        guard !matches.isEmpty else { return nil }
        let line = matches[matchCursor % matches.count]
        matchCursor = backward ? (matchCursor - 1 + matches.count) % matches.count : (matchCursor + 1) % matches.count
        seek(toMs: review.transcript[line].offsetMs)
        return line
    }

    // MARK: Actions

    func copyMoment(_ marker: SessionReview.Marker) {
        copy(review.markdown(for: marker))
    }

    func copyForAgent() {
        let review = self.review
        Task {
            let text = await Task.detached { (try? review.agentMarkdown()) ?? "" }.value
            copy(text)
        }
    }

    private func copy(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    /// The recording when it was moved to Drive and is not on this Mac.
    var offloadedRecording: (path: String, size: Int64)? {
        guard review.recordingURL == nil, let file = review.recording?.file,
              let off = OffloadManifest.load(folder: review.folder).files[file] else { return nil }
        return (file, off.fingerprint.size)
    }

    func openInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([review.folder])
    }

    var driveLink: URL? { entry.sync.link.flatMap(URL.init(string:)) }

    func openInDrive() {
        guard let url = driveLink else { return }
        if url.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) } else { NSWorkspace.shared.open(url) }
    }

    var reviewPage: URL? {
        let url = review.folder.appendingPathComponent("review.html")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func openReviewPage() {
        guard let page = reviewPage else { return }
        NSWorkspace.shared.open(page)
    }
}
