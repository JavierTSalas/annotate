import AnnotateCore
import Foundation

/// Opens session folders and turns engine effects into saved moments.
///
/// A session opens at the first moment, or when recording starts. It ends at
/// stop or at quit. Frames are written off the main thread. A moment commits
/// after its frame is on disk.
@MainActor
final class SessionHost {
    /// The folder that holds the sessions. `ANNOTATE_SESSIONS_ROOT` overrides it.
    let root: URL
    var frames: any FrameProviding
    var config: AnnotationEngine.Config
    /// Runs and ends before the capture starts: the start sound is never in the recording.
    var beforeCapture: (@MainActor () async -> Void)?
    /// Runs when the capture has stopped: the stop sound is never in the recording.
    var afterCapture: (@MainActor () -> Void)?
    /// Runs after a moment is saved: the optional tick.
    var onMomentSaved: (@MainActor () -> Void)?
    /// Called after a moment commits or a session opens or ends.
    var onChange: (() -> Void)?
    /// Starts and stops screen capture for a recording. Set by `AppRecording`.
    var capture: (any SessionCapture)?
    /// Called after a session ends, with its folder: transcript, review page, sync.
    var onSessionEnded: ((URL) -> Void)?
    /// Called after a recording starts: load the speech model ahead of the stop.
    var onRecordingStarted: (() -> Void)?
    /// Called when capture refused to start, for example with no Screen Recording permission.
    var onRecordingRefused: ((any Error) -> Void)?

    private(set) var store: SessionStore?
    /// True while `end()` runs. Capture can take seconds to stop, and no
    /// event may land after the session's end time.
    private(set) var isEnding = false
    /// The open session, or nil once it has started to end.
    var liveStore: SessionStore? { isEnding ? nil : store }
    private(set) var recordingSince: Date?
    private(set) var lastError: String?
    private(set) var momentsSaved = 0
    private var frameTasks: [Int: Task<Void, Never>] = [:]
    private var commitChain: Task<Void, Never>?
    /// The app, window and page in front at a pen-up. Set by the app; nil saves none.
    var screenAtFrame: (@MainActor () async -> ScreenContext?)?
    private var screenTasks: [Int: Task<ScreenContext?, Never>] = [:]

    init(root: URL = SessionHost.defaultRoot(), frames: any FrameProviding, config: AnnotationEngine.Config) {
        self.root = root
        self.frames = frames
        self.config = config
    }

    nonisolated static func defaultRoot(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = environment["ANNOTATE_SESSIONS_ROOT"], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Movies/Annotate", isDirectory: true)
    }

    var isRecording: Bool { recordingSince != nil }
    var folder: URL? { store?.folder }
    var momentCount: Int { store?.manifest.moments.count ?? 0 }

    @discardableResult
    private func openStore(title: String? = nil) -> SessionStore? {
        if let store { return store }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let opened = try SessionStore(root: root, anchor: MonotonicClock.anchor(), title: title, config: config)
            store = opened
            onChange?()
            return opened
        } catch {
            lastError = "Cannot open a session in \(root.path): \(error)"
            return nil
        }
    }

    // MARK: Effects

    /// Writes the frame for a `captureFrame` effect. Playground saves nothing.
    func captureFrame(token: Int, mode: CanvasMode) {
        guard mode != .playground, let store = openStore() else { return }
        let url = store.pendingFrameURL(token: token)
        let frames = self.frames
        frameTasks[token] = Task.detached(priority: .userInitiated) {
            guard let data = try? await frames.currentFramePNG() else { return }
            try? data.write(to: url, options: .atomic)
        }
        if let screenAtFrame { screenTasks[token] = Task { await screenAtFrame() } }
    }

    /// Saves a closed burst once its frame is on disk.
    func commit(_ draft: MomentDraft) {
        guard draft.mode != .playground else { return }
        let waits = frameTasks.filter { $0.key <= draft.frameToken }
        for key in waits.keys { frameTasks[key] = nil }
        let screenTask = screenTasks[draft.frameToken]
        for key in screenTasks.keys where key <= draft.frameToken { screenTasks[key] = nil }
        let previous = commitChain
        commitChain = Task { [weak self] in
            await previous?.value
            for task in waits.values { await task.value }
            let screen = await screenTask?.value
            guard let self, let store = self.store else { return }
            do {
                try store.commit(draft, screen: screen)
                self.momentsSaved += 1
                self.onMomentSaved?()
            } catch {
                self.lastError = "Cannot save a moment: \(error)"
            }
            self.onChange?()
        }
    }

    /// Waits for frames and moments that are still in flight.
    func drain() async {
        for task in frameTasks.values { await task.value }
        await commitChain?.value
    }

    // MARK: Recording and session end

    /// Starts a new session for a recording. Capture registers the video file
    /// through `store.recordingStarted` when it lands.
    func startRecording(title: String? = nil) async {
        await end()
        guard let store = openStore(title: title) else { return }
        if let capture {
            await beforeCapture?()
            do {
                try await capture.start(store: store)
            } catch {
                lastError = "The recording did not start: \(error)"
                onRecordingRefused?(error)
                // No recording: close the session now, so that no empty folder stays open.
                await end()
                return
            }
        }
        recordingSince = Date()
        onRecordingStarted?()
        onChange?()
    }

    /// Stops the recording. `reason` goes to `recording_stopped` and
    /// `session_ended`: bar, menu, cli, quit or a meeting reason.
    func stopRecording(reason: String? = nil) async {
        await end(reason: reason)
    }

    /// Finishes the open session, if any.
    func end(reason: String? = nil) async {
        if let reason { store?.stopReason = reason }
        isEnding = true
        defer { isEnding = false }
        await drain()
        var endMs = MonotonicClock.nowMs()
        if recordingSince != nil, let capture {
            if let videoEnd = await capture.stop() { endMs = videoEnd }
            afterCapture?()
        }
        recordingSince = nil
        guard let store else { return }
        do {
            try store.finish(atMonotonicMs: endMs)
        } catch {
            lastError = "Cannot finish the session: \(error)"
        }
        self.store = nil
        onChange?()
        // A session with nothing in it (Record failed, or the pen went on and
        // off with no drawing) leaves no folder behind.
        if store.manifest.moments.isEmpty && store.manifest.recordings.isEmpty {
            try? FileManager.default.removeItem(at: store.folder)
            return
        }
        onSessionEnded?(store.folder)
    }
}

/// Frames until the capture layer lands: the ink alone, rendered over the
/// backdrop of the mode. The capture layer replaces it with real screen frames.
final class InkSnapshotFrameProvider: FrameProviding {
    private let source: @MainActor @Sendable () -> InkSnapshot?

    init(source: @escaping @MainActor @Sendable () -> InkSnapshot?) {
        self.source = source
    }

    func currentFramePNG() async throws -> Data {
        guard let snap = await source() else { throw InkRenderer.RenderError.context }
        return try InkRenderer.png(snap)
    }
}
