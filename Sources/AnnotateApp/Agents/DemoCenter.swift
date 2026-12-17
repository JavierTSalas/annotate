import AnnotateCore
import AppKit
import AVFoundation
import Observation
import SwiftUI

/// The agent demo in the app: add it, guide the person through four steps, watch the
/// files while an agent works, and run an agent in the controlled context on request.
@MainActor
@Observable
final class DemoCenter {
    /// The folder of the demo, when it is in the sessions folder.
    private(set) var folder: URL?
    // What the guide knows. `AgentGuide` turns it into cards, checks and buttons.
    private(set) var momentClicked = false
    private(set) var askedAt: Date?
    var skipped: Set<AgentGuide.Step> = []
    private(set) var progress: DemoProgress?
    private(set) var runFailure: String?
    /// The step the person opened with a dot. Nil follows the guide.
    var viewing: AgentGuide.Step?
    /// The guide card shows on the demo review. "Agent guide" opens it again.
    var showGuide = true
    /// The mark draws itself once, when the last check lights.
    private(set) var celebrating = false
    private(set) var adding = false
    /// "Claude Code · reading moment 3…" while an agent works on the demo.
    private(set) var activityLine: String?
    /// The agent of the run that Annotate started, while it runs.
    private(set) var running: LocalAgent?
    private(set) var runsStarted = 0
    /// The last text of a run that Annotate started. Check 5 reads it.
    private(set) var answer: String?
    private(set) var lastError: String?

    /// Runs that one launch of the app may start. Each run costs the person tokens.
    static let maxRuns = 10

    @ObservationIgnored let root: URL
    /// Nil in a test with no store of its own: then nothing reads or writes the real dictionary.
    @ObservationIgnored let dictionary: DictionaryStore?
    @ObservationIgnored let activity: AgentActivityLog
    /// Opens a session by its folder name. The window state sets it.
    @ObservationIgnored var open: (String) async -> Void = { _ in }
    /// Reads the sessions folder again.
    @ObservationIgnored var refreshLibrary: () async -> Void = {}
    /// Writes the video of the demo. Tests swap it for nothing.
    @ObservationIgnored var renderVideo: @Sendable (URL) async -> Void = { url in await DemoVideo.write(to: url) }
    /// Moves the folder of the demo to the Trash. Tests delete it.
    @ObservationIgnored var trash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var runTask: Task<Void, Never>?

    /// True until an agent is connected: the sidebar shows a dot beside "Agents".
    private(set) var invites = true

    init(library: LibraryModel, dictionary: DictionaryStore?, activity: AgentActivityLog = AgentActivityLog()) {
        root = library.library.root
        self.dictionary = dictionary
        self.activity = activity
    }

    /// Draws the four screens off the main thread where the demo is offered, so they are ready
    /// before the click. Once for each launch.
    nonisolated static func prepare() {
        guard !DemoScreenCache.shared.isWarm else { return }
        Task.detached(priority: .utility) { DemoScreenCache.shared.warm() }
    }

    /// Draws the four screens now, for a test or a warm-up that waits for them.
    nonisolated static func warmScreens() async {
        await Task.detached(priority: .userInitiated) { DemoScreenCache.shared.warm() }.value
    }

    /// Adds the demo when it is not there, and opens it. Every entry point calls this.
    func open(in state: SessionsState) { state.startDemo() }

    func setConnected(_ any: Bool) { if invites == any { invites = !any } }

    var exists: Bool { folder != nil }
    var id: String? { folder?.lastPathComponent }
    var canRun: Bool { running == nil && runsStarted < Self.maxRuns }

    /// The demo as the library sees it: no read of the folder.
    func sync(entries: [LibraryEntry]) {
        let found = entries.first { $0.isDemo == true }?.folder
        if found != folder { folder = found }
    }

    /// Looks for the demo in the sessions folder. It only reads.
    func find() async {
        let root = self.root
        folder = await Task.detached(priority: .utility) { DemoSession.find(root: root) }.value
    }

    /// "Try the agent demo": writes the demo when it is not there and opens it. The review
    /// shows at once; the video comes a moment later.
    func start() {
        guard !adding else { return }
        adding = true
        lastError = nil
        Task {
            defer { adding = false }
            let root = self.root
            let made = await Task.detached(priority: .userInitiated) { () -> Result<Added, Error> in
                if let found = DemoSession.find(root: root) { return .success(Added(folder: found, isNew: false)) }
                return Result {
                    let folder = try DemoSession.add(root: root, screens: { DemoScreenCache.shared.png($0) })
                    // One read of the manifest for the video and the screenshots.
                    let manifest = try? SessionStore.load(folder: folder)
                    let video = manifest?.recordings.first.map { folder.appendingPathComponent($0.file) }
                    // No empty file where the video goes: the review shows the screenshots until it is there.
                    if let video, ((try? FileManager.default.attributesOfItem(atPath: video.path))?[.size] as? Int ?? 0) == 0 {
                        try? FileManager.default.removeItem(at: video)
                    }
                    let shots = manifest?.moments.map { $0.screenshot.map { folder.appendingPathComponent($0) } } ?? []
                    return Added(folder: folder, isNew: true, video: video, screenshots: shots)
                }
            }.value
            switch made {
            case .failure(let error):
                lastError = "The demo could not be added: \(error.localizedDescription)"
            case .success(let added):
                let folder = added.folder, isNew = added.isNew
                self.folder = folder
                if isNew {
                    restartGuide()
                    keepPictures(added)
                }
                showGuide = true
                await refreshLibrary()
                await open(folder.lastPathComponent)
                startWatching()
                if isNew, let video = added.video {
                    let render = renderVideo
                    // The render is not isolated: it runs off the main thread. The refresh comes back to it.
                    Task { [weak self] in
                        await render(video)
                        await self?.refreshLibrary()
                    }
                }
            }
        }
    }

    /// What `start` found or wrote.
    private struct Added: Sendable {
        var folder: URL
        var isNew: Bool
        var video: URL?
        /// The screenshot of each moment, in the order of the scenes.
        var screenshots: [URL?] = []
    }

    /// Puts the pictures of the screens, drawn at launch, in the caches of the review and the
    /// list. The open then reads no picture from the disk.
    private func keepPictures(_ added: Added) {
        let ready = DemoScreenCache.shared.ready()
        // One moment for each scene. Else the order is not sure, and the files are read as usual.
        guard added.screenshots.count == DemoMeeting.scenes.count else { return }
        for (n, url) in added.screenshots.enumerated() {
            guard let url, let pictures = ready[DemoMeeting.scenes[n].number] else { continue }
            ThumbnailCache.shared.store(pictures.thumbnail, for: url)
            if n == 0 { PosterStore.shared.store(pictures.poster, folder: added.folder) }
        }
    }

    // MARK: The guide

    /// The guide for this moment, from the agents that `agents` found.
    func guide(_ agents: AgentsModel, now: Date = Date()) -> AgentGuide {
        let found = agents.rows.filter { $0.state != .notInstalled }.map(\.client.label)
        let connected = agents.rows.filter { $0.state.isConnected }.map(\.client.label)
        return AgentGuide(AgentGuide.Input(
            demoAdded: exists, momentClicked: momentClicked, agentsFound: found, agentsConnected: connected,
            asked: askedAt != nil, running: running != nil, progress: progress, skipped: skipped,
            secondsSinceAsk: askedAt.map { Int(now.timeIntervalSince($0)) }, runFailure: runFailure))
    }

    /// The card on show: the one the person opened, else the one the guide waits for, else the last.
    func shownStep(_ guide: AgentGuide) -> AgentGuide.Step {
        viewing ?? guide.current ?? .watch
    }

    private func restartGuide() {
        momentClicked = false
        askedAt = nil
        skipped = []
        progress = nil
        runFailure = nil
        viewing = nil
        answer = nil
        celebrating = false
    }

    /// A click on a moment of the demo.
    func didLook() {
        guard !momentClicked else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            momentClicked = true
            if viewing == .look { viewing = nil }
        }
    }

    func skip(_ step: AgentGuide.Step) {
        withAnimation(.easeOut(duration: 0.15)) {
            skipped.insert(step)
            if viewing == step { viewing = nil }
        }
    }

    func copyPrompt() {
        copyToClipboard(DemoMeeting.prompt)
        withAnimation(.easeOut(duration: 0.15)) {
            askedAt = Date()
            runFailure = nil
            viewing = nil
        }
        startWatching()
    }

    /// Reads the files of the demo once a second while the guide or the review is open.
    func startWatching() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stopWatching() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// The review of the demo closed. A run of "Run it for me" keeps the watch until it ends.
    func stopWatchingUnlessRunning() {
        guard running == nil else { return }
        stopWatching()
    }

    func poll() async {
        guard let folder else { return }
        let dictionary = self.dictionary, activity = self.activity, answer = self.answer
        let (progress, line) = await Task.detached(priority: .utility) { () -> (DemoProgress, String?) in
            let p = DemoChecks.progress(folder: folder, dictionary: dictionary, activity: activity, answer: answer)
            return (p, AgentLiveLine.line(activity: activity.load(), session: folder.lastPathComponent, now: Date()))
        }.value
        if line != activityLine { activityLine = line }
        guard progress != self.progress else { return }
        let finished = progress.isComplete && self.progress?.isComplete != true
        withAnimation(.easeOut(duration: 0.2)) { self.progress = progress }
        if finished { celebrate() }
    }

    private func celebrate() {
        celebrating = true
        // The done cue, when sounds are on. The player is silent in tests.
        _ = CuePlayer.shared.play(.done)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "All five checks passed. Your agent reviewed the meeting.",
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Run it for me

    /// Starts the agent's command line in the controlled context. It sees the demo and nothing else.
    func run(_ agent: LocalAgent, connector: AgentConnector) {
        // No dictionary store, no run: the run writes the terms of the demo there.
        guard canRun, let folder, let dictionary else { return }
        guard let executable = connector.executable(agent == .claudeCode ? .claudeCode : .codex) else {
            runFailure = "\(agent.label) is not on this Mac. Copy the prompt instead."
            return
        }
        runsStarted += 1
        running = agent
        answer = nil
        withAnimation(.easeOut(duration: 0.15)) {
            askedAt = Date()
            runFailure = nil
            viewing = nil
        }
        startWatching()
        let job = DemoSession.runJob(folder: folder, annotate: connector.tool, dictionary: dictionary)
        runTask = Task {
            let result: Result<LocalAgentRunner.Answer, Error>
            do {
                let context = try AgentContext.make()
                defer { context.close() }
                let command = try LocalAgentIsolation.command(for: agent, executable: executable, job: job, in: context)
                let check = AgentStreamCheck(agent: agent, context: context, server: job.server)
                result = .success(try await LocalAgentRunner(timeout: 360).run(command, check: check))
            } catch {
                result = .failure(error)
            }
            running = nil
            switch result {
            case .success(let a): answer = a.text
            case .failure(let error as LocalAgentRunner.Failure): runFailure = error.description
            case .failure(is CancellationError): break
            case .failure(let error): runFailure = error.localizedDescription
            }
            await poll()
        }
    }

    func stopRun() {
        runTask?.cancel()
        runTask = nil
        running = nil
    }

    // MARK: Reset and remove

    /// Puts the demo back to its first state. The guide starts again.
    func reset() {
        stopRun()
        let root = self.root, dictionary = self.dictionary, activity = self.activity
        Task {
            _ = await Task.detached { try? DemoSession.reset(root: root, dictionary: dictionary, activity: activity) }.value
            restartGuide()
            showGuide = true
            await refreshLibrary()
            await poll()
        }
    }

    /// Moves the demo to the Trash and forgets what it taught.
    func remove() {
        stopRun()
        stopWatching()
        guard let folder else { return }
        let dictionary = self.dictionary, activity = self.activity, trash = self.trash
        Task {
            await Task.detached {
                try? trash(folder)
                try? DemoSession.forget(session: folder.lastPathComponent, dictionary: dictionary, activity: activity)
            }.value
            self.folder = nil
            restartGuide()
            await refreshLibrary()
        }
    }
}

/// The PNGs of the four demo screens, drawn once for each launch, with the thumbnail and
/// the poster of each. A new demo opens with its pictures in memory: no read of the files.
final class DemoScreenCache: @unchecked Sendable {
    static let shared = DemoScreenCache()
    private let lock = NSLock()
    private var pngs: [Int: Data] = [:]
    private var pictures: [Int: Pictures] = [:]

    struct Pictures: @unchecked Sendable {
        let thumbnail: CGImage
        let poster: CGImage
    }

    func png(_ scene: Int) -> Data? {
        lock.lock()
        if let hit = pngs[scene] { lock.unlock(); return hit }
        lock.unlock()
        guard let data = DemoScreens.png(scene: scene) else { return nil }
        lock.lock()
        pngs[scene] = data
        lock.unlock()
        return data
    }

    /// The thumbnail and the poster of a screen. Made from the PNG once.
    func pictures(_ scene: Int) -> Pictures? {
        lock.lock()
        if let hit = pictures[scene] { lock.unlock(); return hit }
        lock.unlock()
        guard let data = png(scene), let thumbnail = ThumbnailCache.thumbnail(data), let poster = PosterStore.poster(data) else { return nil }
        let made = Pictures(thumbnail: thumbnail, poster: poster)
        lock.lock()
        pictures[scene] = made
        lock.unlock()
        return made
    }

    func warm() { for scene in 1...4 { _ = pictures(scene) } }

    var isWarm: Bool { lock.lock(); defer { lock.unlock() }; return pictures.count == 4 }

    /// The pictures that are ready, by scene. It draws nothing.
    func ready() -> [Int: Pictures] { lock.lock(); defer { lock.unlock() }; return pictures }
}

/// The short video of the demo: the four screens, with the ink from the moment the pen comes
/// down until the person clears it. One frame a second, no audio.
enum DemoVideo {
    /// Which picture shows at a time: the scene, and whether its ink is on.
    static func frame(atMs ms: Int64, gapMs: Int64 = AnnotationEngine.Config().momentGapMs) -> (scene: Int, ink: Bool) {
        let scene = DemoMeeting.scenes.last { $0.shownAtMs <= ms } ?? DemoMeeting.scenes[0]
        let inkOn = ms >= (scene.strokeStartsMs.first ?? .max) && ms < scene.atMs + gapMs + 500
        return (scene.number, inkOn)
    }

    static func write(to url: URL) async {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".demo-video-\(UUID().uuidString).mp4")
        do {
            let w = DemoScreens.width, h = DemoScreens.height
            let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            ])
            input.expectsMediaDataInRealTime = false
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
            ])
            writer.add(input)
            guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            writer.startSession(atSourceTime: .zero)
            var cache: [String: CVPixelBuffer] = [:]
            let seconds = Int(DemoMeeting.durationMs / 1000)
            for t in 0..<seconds {
                let f = frame(atMs: Int64(t) * 1000)
                let key = "\(f.scene)-\(f.ink)"
                if cache[key] == nil { cache[key] = pixelBuffer(DemoScreens.canvas(scene: f.scene, ink: f.ink)) }
                guard let buffer = cache[key] else { continue }
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
                adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(t), timescale: 1))
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(seconds), timescale: 1))
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            _ = try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: tmp, to: url)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    private static func pixelBuffer(_ canvas: DemoCanvas) -> CVPixelBuffer? {
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, canvas.width, canvas.height, kCVPixelFormatType_32BGRA, nil, &out)
        guard let buffer = out else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<canvas.height {
            for x in 0..<canvas.width {
                let c = canvas.colour(x: x, y: y) ?? 0
                let p = y * row + x * 4
                bytes[p] = UInt8(c & 0xFF)
                bytes[p + 1] = UInt8((c >> 8) & 0xFF)
                bytes[p + 2] = UInt8((c >> 16) & 0xFF)
                bytes[p + 3] = 0xFF
            }
        }
        return buffer
    }
}
