import AnnotateCore
import AppKit
import AVKit
import Observation

enum ReviewTab: String, Hashable, CaseIterable {
    case work = "Work", summary = "Summary", transcript = "Transcript", moments = "Moments"
}

/// Playback, the transcript position and the side panel of one open session.
@MainActor
@Observable
final class ReviewModel {
    let review: SessionReview
    /// The library row: updated when the sync state or the insights change.
    var entry: LibraryEntry
    let player: AVPlayer?
    /// The recording plays from Drive, a part at a time.
    let isStreaming: Bool
    private(set) var currentMs: Int64 = 0
    private(set) var isPlaying = false
    /// Playback waits for bytes from Drive.
    private(set) var isBuffering = false
    /// Why the recording does not play, for example offline.
    private(set) var problem: String?
    private(set) var rate: Float = 1
    var isMuted = false { didSet { player?.isMuted = isMuted } }
    var showCaptions = false
    var tab: ReviewTab
    /// What the agents did with this session. The Work tab shows it.
    let work: WorkModel
    var tabs: [ReviewTab] { work.isShown ? ReviewTab.allCases : ReviewTab.allCases.filter { $0 != .work } }
    private(set) var activeLine: Int?
    /// The moment that shows large when the session has no recording.
    var shownMoment = 0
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
    @ObservationIgnored private var waiting: NSKeyValueObservation?
    @ObservationIgnored private var failure: NSKeyValueObservation?
    @ObservationIgnored private var stream: DriveStream?

    static let rates: [Float] = [1, 1.25, 1.5, 1.75, 2]

    init(review: SessionReview, entry: LibraryEntry, stream source: StorageModel.Source? = nil) {
        self.review = review
        self.entry = entry
        let insights = entry.insights
        work = WorkModel(folder: entry.folder, isDemo: entry.isDemo == true)
        tab = work.isShown ? .work : insights?.summary != nil || !entry.people.isEmpty ? .summary
            : !review.transcript.isEmpty ? .transcript : !review.markers.isEmpty ? .moments : .summary
        var item: AVPlayerItem?
        var drive: DriveStream?
        if let url = review.recordingURL {
            item = AVPlayerItem(url: url)
        } else if case .file(let url)? = source {
            item = AVPlayerItem(url: url)
        } else if case .drive(let s)? = source {
            drive = s
            item = AVPlayerItem(asset: s.asset)
            item?.preferredForwardBufferDuration = 20
        }
        stream = drive
        isStreaming = drive != nil
        player = item.map(AVPlayer.init(playerItem:))
        player?.actionAtItemEnd = .pause
        drive?.onProblem = { [weak self] text in self?.problem = text }
        observer = player?.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t) }
        }
        waiting = player?.observe(\.timeControlStatus) { [weak self] player, _ in
            let waits = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            Task { @MainActor in self?.isBuffering = waits }
        }
        failure = item?.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in
                guard let self, self.problem == nil else { return }
                self.problem = self.isStreaming ? "Drive did not send the recording. Try again, or download it."
                    : "This recording does not play. The file may not be complete."
            }
        }
    }

    /// Stops playback and removes the observers. Call when the view goes away.
    func close() {
        work.stop()
        player?.pause()
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        waiting = nil
        failure = nil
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
        // A stream lands on the nearest key frame, so that a jump does not read more than it needs.
        let slack = isStreaming ? CMTime(value: 1, timescale: 1) : .zero
        player?.seek(to: CMTime(value: currentMs, timescale: 1000), toleranceBefore: slack, toleranceAfter: slack)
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

    /// J K L: back, pause, forward. A second L doubles the speed.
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

    /// Shows a moment: in the recording, or its picture when there is none.
    /// Called when the person opens a moment. The agent guide counts it as step 1.
    @ObservationIgnored var onShowMoment: (() -> Void)?

    func show(_ marker: SessionReview.Marker) {
        onShowMoment?()
        if let i = review.markers.firstIndex(where: { $0.id == marker.id }) { shownMoment = i }
        seek(toMs: marker.positionMs)
    }

    func speaker(_ s: Speaker) -> String { entry.speakers[s] }

    /// The words that play now, for the captions.
    var caption: String? {
        guard showCaptions, let line = activeLine else { return nil }
        let seg = review.transcript[line]
        let end = seg.offsetMs + seg.endedAt.milliseconds(since: seg.startedAt)
        return currentMs <= end + 1_200 ? seg.text : nil
    }

    // MARK: Actions

    func copyMoment(_ marker: SessionReview.Marker) { copyToClipboard(review.markdown(for: marker)) }

    /// The recording when it was moved to Drive and is not on this Mac.
    var offloadedRecording: (path: String, size: Int64)? {
        guard review.recordingURL == nil, let file = review.recording?.file,
              let off = OffloadManifest.load(folder: review.folder).files[file] else { return nil }
        return (file, off.fingerprint.size)
    }
}

/// Everything that a person can copy or open from a session, for the Share menu,
/// the right-click menu and the shortcuts.
@MainActor
enum SessionActions {
    /// The session as Markdown with the paths of its screenshots.
    static func copyForAgent(_ e: LibraryEntry) {
        let folder = e.folder
        Task {
            let text = await Task.detached(priority: .userInitiated) { (try? SessionReview(folder: folder).agentMarkdown()) ?? "" }.value
            copyToClipboard(text)
        }
    }

    static func copyPath(_ e: LibraryEntry) { copyToClipboard(e.folder.path) }

    static func link(_ e: LibraryEntry) -> URL? { e.sync.link.flatMap(URL.init(string:)) }

    static func copyLink(_ e: LibraryEntry) { if let url = link(e) { copyToClipboard(url.absoluteString) } }

    static func copyTranscript(_ e: LibraryEntry) {
        let folder = e.folder, names = e.speakers, title = e.displayTitle
        Task {
            let text = await Task.detached(priority: .userInitiated) { () -> String in
                let lines = (try? SessionStore.loadTranscript(folder: folder)) ?? []
                return ([title, ""] + lines.map { "[\(SessionMarkdown.clock($0.offsetMs))] \(names[$0.speaker]): \($0.text)" })
                    .joined(separator: "\n") + "\n"
            }.value
            copyToClipboard(text)
        }
    }

    /// The notes to paste in a message or a document: title, time, people, summary, follow-ups.
    static func notes(_ e: LibraryEntry) -> String {
        var out = [e.displayTitle, e.startedAt.date.formatted(date: .complete, time: .shortened)
                   + (e.durationMs.map { " · " + SessionsStyle.length($0) } ?? "")]
        if !e.people.isEmpty { out.append("With " + e.people.map(\.shortLabel).joined(separator: ", ")) }
        if let s = e.insights?.summary { out += ["", s] }
        if let chapters = e.insights?.chapters, !chapters.isEmpty {
            out += [""] + chapters.map { "\(SessionsStyle.clock($0.offsetMs))  \($0.title)" }
        }
        if let items = e.insights?.actionItems, !items.isEmpty { out += ["", "Follow-ups"] + items.map { "- " + $0 } }
        if let url = link(e), !url.isFileURL { out += ["", url.absoluteString] }
        return out.joined(separator: "\n") + "\n"
    }

    static func copyNotes(_ e: LibraryEntry) { copyToClipboard(notes(e)) }
    static func showInFinder(_ e: LibraryEntry) { NSWorkspace.shared.activateFileViewerSelecting([e.folder]) }

    static func openInDrive(_ e: LibraryEntry) {
        guard let url = link(e) else { return }
        if url.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) } else { NSWorkspace.shared.open(url) }
    }

    static func openReviewPage(_ e: LibraryEntry) { NSWorkspace.shared.open(e.folder.appendingPathComponent("review.html")) }

    /// What the share sheet of macOS sends: the recording, else the link, else the notes.
    static func shareItems(_ e: LibraryEntry) -> [Any] {
        if let url = link(e), !url.isFileURL { return [url] }
        if let file = (try? SessionStore.load(folder: e.folder))?.recordings.first?.file {
            let url = e.folder.appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: url.path) { return [url] }
        }
        return [notes(e)]
    }
}
