import AnnotateCapture
import AnnotateCore
import AppKit

/// Starts and stops screen capture for a recording session. `SessionHost`
/// calls it from `startRecording` and `end`.
@MainActor
protocol SessionCapture: AnyObject {
    /// Starts capture into the open session and registers the recording with
    /// the store. Returns when the first frame is in the file.
    func start(store: SessionStore) async throws
    /// Stops capture. Returns the host time of the end of the video in ms,
    /// or nil when no recording ran or the stop failed.
    func stop() async -> Int64?
}

/// Wires the capture layer into the app.
///
/// - Record (bar, menu, control socket) starts a `ScreenRecorder` into the
///   open session folder. Frame 0 sets the recording name, so each moment's
///   `video_offset_ms` matches the video.
/// - During a recording, a moment frame is the newest frame of the video.
///   The ink is a window on screen, so the frame contains it.
/// - With no recording, a moment frame is a one-shot screenshot when Screen
///   Recording is granted, and the ink alone when it is not.
/// - The floating bar and the wheel are left out of the video and the frames.
/// - Every other window of Annotate is in the video, also one that opens while
///   the recording runs: `CaptureWindowKeeper`.
///
/// `ANNOTATE_CAPTURE_SOURCE=synthetic` swaps the screen for
/// `SyntheticCaptureSource`, for tests and for CI with no permission.
@MainActor
final class AppRecording: SessionCapture {
    private weak var model: AppModel?
    let frames: AppFrameProvider
    private let useSynthetic: Bool
    private var recorder: ScreenRecorder?
    private var keeper: CaptureWindowKeeper?
    private(set) var lastResult: ScreenRecorder.Result?

    init(model: AppModel, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.model = model
        useSynthetic = environment["ANNOTATE_CAPTURE_SOURCE"] == "synthetic"
        let ink = model.session.frames
        frames = AppFrameProvider(ink: ink, synthetic: useSynthetic)
        frames.oneShotTarget = { [weak model] in
            guard let model else { return (nil, []) }
            return (model.controller.display, Self.excludedWindows(model))
        }
    }

    /// Registers the launch handler. Call once, before the app runs.
    static func register() {
        AppHooks.launchHandlers.append { model in
            let recording = AppRecording(model: model)
            model.session.capture = recording
            model.session.frames = recording.frames
            Self.shared = recording
        }
    }

    /// The instance that the launch handler made. The control socket uses it.
    static var shared: AppRecording?

    var isRecording: Bool { recorder != nil }

    /// True when the recording took the sound of the Mac from ScreenCaptureKit because its tap
    /// gave only silence, or did not start.
    static func tapGaveNoSound(source: String?, warnings: [String]) -> Bool {
        source == "screencapturekit" && !warnings.isEmpty
    }

    static func excludedWindows(_ model: AppModel) -> [CGWindowID] {
        model.status().windows.excludedFromCapture.compactMap { CGWindowID(exactly: $0) }
    }

    private func makeSource(display: CGDirectDisplayID?, excluded: [CGWindowID]) -> CaptureSource {
        if useSynthetic { return SyntheticCaptureSource() }
        return ScreenCaptureSource(displayID: display, excludedWindowIDs: excluded)
    }

    // MARK: SessionCapture

    func start(store: SessionStore) async throws {
        guard recorder == nil, let model else { throw CaptureError.alreadyRunning }
        let source = makeSource(display: model.controller.display, excluded: Self.excludedWindows(model))
        // The recorder names the file from frame 0. The store derives the same
        // name in `recordingStarted`, on the main actor, after the first frame.
        let folder = store.folder
        let anchor = store.anchor
        let recorder = ScreenRecorder(source: source, settings: RecordingSettings(model.settings)) { started in
            folder.appendingPathComponent(Recording.fileName(startedAt: anchor.utc(atMonotonicMs: started.hostMs)))
        }
        try await recorder.start()
        guard let started = recorder.started else {
            _ = try? await recorder.stop()
            throw CaptureError.noFrames
        }
        let url = try store.recordingStarted(
            atMonotonicMs: started.hostMs, widthPx: started.size.width, heightPx: started.size.height,
            codec: started.codec.manifestName, audioTracks: started.audioTracks)
        if url != recorder.liveFileURL {
            NSLog("Annotate: recording file \(recorder.liveFileURL?.lastPathComponent ?? "none") differs from \(url.lastPathComponent)")
        }
        self.recorder = recorder
        frames.attach(recorder)
        if let screen = source as? ScreenCaptureSource {
            keeper = CaptureWindowKeeper(kept: screen.keptWindowIDs, hooks: .init(
                visible: { CaptureWindowKeeper.visibleWindows() },
                chrome: { [weak model] in model.map { Set(Self.excludedWindows($0)) } ?? [] },
                rebuild: { chrome in await screen.refreshFilter(excluding: Array(chrome)) }))
            keeper?.start()
        }
    }

    func stop() async -> Int64? {
        guard let recorder else { return nil }
        self.recorder = nil
        keeper?.stop()
        keeper = nil
        frames.attach(nil)
        do {
            let result = try await recorder.stop()
            lastResult = result
            for warning in result.warnings { NSLog("Annotate: recording warning: \(warning)") }
            // The tap gave silence while other apps played, or did not start:
            // the System Audio Recording permission is likely missing. The
            // guide opens the setting and closes when it hears sound.
            if Self.tapGaveNoSound(source: result.systemAudioSource, warnings: result.warnings) {
                // The proof of an earlier day does not hold any more.
                PermissionCenter.shared.systemAudioWasLost()
                if !PermissionGuide.isVisible { PermissionGuide.show(.system(.systemAudio)) }
            }
            return result.endedHostMs
        } catch {
            NSLog("Annotate: the recording did not stop cleanly: \(error)")
            return nil
        }
    }
}

/// Moment frames for the app. See `AppRecording`.
final class AppFrameProvider: FrameProviding, @unchecked Sendable {
    private let ink: any FrameProviding
    private let synthetic: Bool
    private let lock = NSLock()
    private var recorder: ScreenRecorder?
    private var target: (@MainActor @Sendable () -> (CGDirectDisplayID?, [CGWindowID]))?

    /// The display and the windows to leave out, for a one-shot frame.
    var oneShotTarget: (@MainActor @Sendable () -> (CGDirectDisplayID?, [CGWindowID]))? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return target
        }
        set {
            lock.lock()
            target = newValue
            lock.unlock()
        }
    }

    init(ink: any FrameProviding, synthetic: Bool) {
        self.ink = ink
        self.synthetic = synthetic
    }

    func attach(_ recorder: ScreenRecorder?) {
        lock.lock()
        self.recorder = recorder
        lock.unlock()
    }

    private func currentRecorder() -> ScreenRecorder? {
        lock.lock()
        defer { lock.unlock() }
        return recorder
    }

    func currentFramePNG() async throws -> Data {
        let asked = MonotonicClock.nowMs()
        if let recorder = currentRecorder() {
            // The pen-up is on screen one frame after it happens. Take a
            // frame captured within one frame of the request, or wait up to
            // 300 ms for one. ScreenCaptureKit sends no frame while the screen
            // is still, so after the wait the newest frame is the screen as
            // it is: nothing changed since it was taken.
            var latest = recorder.currentFrameWithTime()
            var waited = 0
            while let frame = latest, frame.hostMs < asked - 34, waited < 30 {
                try? await Task.sleep(for: .milliseconds(10))
                waited += 1
                latest = recorder.currentFrameWithTime() ?? frame
            }
            if let frame = latest?.frame {
                return try ImageEncoding.png(ImageEncoding.cgImage(from: frame))
            }
        }
        if synthetic {
            return try ImageEncoding.png(try await SyntheticCaptureSource().snapshot(maxLongEdge: 2560))
        }
        if CGPreflightScreenCaptureAccess(), let target = await oneShotTarget?() {
            let source = ScreenCaptureSource(displayID: target.0, excludedWindowIDs: target.1)
            if let image = try? await source.snapshot(maxLongEdge: 2560) {
                return try ImageEncoding.png(image)
            }
        }
        return try await ink.currentFramePNG()
    }
}
