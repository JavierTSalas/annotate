import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

/// The real screen: one ScreenCaptureKit stream for one display.
///
/// - Excludes the given windows (the floating bar and the wheel), so they
///   are not in the recording. The ink overlay is not excluded. A window that
///   the app opens while it records comes into the video with `refreshFilter`
///   (see `CaptureWindows`).
/// - System audio excludes the audio of Annotate itself.
/// - Microphone capture uses ScreenCaptureKit (macOS 15 or later), so screen,
///   system audio and microphone share the host clock.
/// - Only complete frames reach the handler. Idle frames (no change on
///   screen) are skipped; the writer holds the last frame.
public final class ScreenCaptureSource: NSObject, CaptureSource, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public let name = "screen"
    public let displayID: CGDirectDisplayID?
    public let excludedWindowIDs: [CGWindowID]
    public let microphoneDeviceID: String?

    private let sampleQueue = DispatchQueue(label: "annotate.capture.sck", qos: .userInteractive)
    private let lock = NSLock()
    // Guarded by `lock`.
    private var stream: SCStream?
    private var meetingStream: SCStream?
    private var meetingApps: [String] = []
    private var handler: (@Sendable (SampleBox, MediaKind) -> Void)?
    private var filter: SCContentFilter?
    /// The windows to leave out now. `refreshFilter` can give a new list.
    private var leftOut: [CGWindowID]
    /// The windows of this app that the filter keeps in the video.
    private var kept: Set<CGWindowID> = []
    private var stopError: Error?
    private var tap: SystemAudioTap?
    private var systemAudioVia = "none"
    private var problems: [String] = []
    /// Which system audio reaches the handler. See `routeTapAudio`.
    private var audioRoute = AudioRoute.undecided
    private var tapZeroFrames: Int64 = 0
    private var sckSoundFrames: Int64 = 0

    private enum AudioRoute { case undecided, tap, screenCaptureKit }

    /// Seconds of exact digital zeros from the tap, while ScreenCaptureKit
    /// hears sound, before the source switches to ScreenCaptureKit audio.
    static let tapSilenceLimitSeconds = 3.0


    /// - Parameters:
    ///   - displayID: the display to record. `nil`: the main display.
    ///   - excludedWindowIDs: windows to leave out of the video.
    ///   - microphoneDeviceID: an `AVCaptureDevice.uniqueID`. `nil`: the system default.
    public init(displayID: CGDirectDisplayID? = nil, excludedWindowIDs: [CGWindowID] = [],
                microphoneDeviceID: String? = nil) {
        self.displayID = displayID
        self.excludedWindowIDs = excludedWindowIDs
        self.leftOut = excludedWindowIDs
        self.microphoneDeviceID = microphoneDeviceID
    }

    /// The windows of this app that are in the video, after `start`.
    public var keptWindowIDs: Set<CGWindowID> { locked { kept } }

    /// Builds the filter again from the windows that exist now, and gives it to the running
    /// stream. The app calls it when it shows a window that the filter does not keep: a
    /// menu, a popover, a sheet, a new window. The stream goes on; only its filter changes.
    /// - Parameter windowIDs: the windows to leave out, as they are now.
    /// - Returns: the windows of this app that are in the video now, or nil when no
    ///   recording runs or the new filter failed. The old filter then still runs.
    public func refreshFilter(excluding windowIDs: [CGWindowID]) async -> Set<CGWindowID>? {
        guard let stream = locked({ self.stream }) else { return nil }
        let before = locked { () -> [CGWindowID] in
            let old = self.leftOut
            self.leftOut = windowIDs
            return old
        }
        do {
            let (filter, _, _) = try await makeFilter()
            try await stream.updateContentFilter(filter)
            return locked {
                self.filter = filter
                return self.kept
            }
        } catch {
            locked { self.leftOut = before }
            NSLog("Annotate: the recording kept its window filter: \(error.localizedDescription)")
            return nil
        }
    }

    /// Bundle ids whose audio goes to the meeting track, after `start`.
    public var meetingAppsCaptured: [String] { locked { meetingApps } }

    /// Where system audio comes from after `start`: "tap" (Core Audio
    /// process tap), "screencapturekit" (fallback) or "none".
    public var systemAudioSource: String { locked { systemAudioVia } }

    public var warnings: [String] { locked { problems } }

    public var systemAudioRoute: String? { systemAudioSource }

    /// The error that stopped the stream, if the system stopped it.
    public var lastError: Error? { locked { stopError } }

    private func locked<R>(_ body: () throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: CaptureSource

    public func start(settings: RecordingSettings,
                      handler: @escaping @Sendable (SampleBox, MediaKind) -> Void) async throws -> PixelSize {
        guard locked({ self.stream == nil }) else { throw CaptureError.alreadyRunning }
        let (filter, content, display) = try await makeFilter()
        let size = Self.pixelSize(of: filter, maxLongEdge: settings.maxLongEdge)

        var microphone = settings.microphone
        if microphone { microphone = Self.microphoneAllowed() }

        // ScreenCaptureKit system audio always runs when system audio is on.
        // With the tap on, it is the backup: see `routeTapAudio`.
        let sckSystemAudio = settings.systemAudio
        let wantTap = settings.systemAudio && settings.systemAudioTap

        let config = SCStreamConfiguration()
        config.width = size.width
        config.height = size.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(settings.framesPerSecond))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorSpaceName = CGColorSpace.sRGB
        config.queueDepth = 6
        config.showsCursor = true
        config.capturesAudio = sckSystemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = Int(settings.audioSampleRate)
        config.channelCount = 2
        config.captureMicrophone = microphone
        if microphone, let microphoneDeviceID { config.microphoneCaptureDeviceID = microphoneDeviceID }

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        if sckSystemAudio { try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue) }
        if microphone { try newStream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: sampleQueue) }

        locked {
            self.stream = newStream
            self.handler = handler
            self.filter = filter
            self.stopError = nil
            self.tap = nil
            self.problems = []
            self.tapZeroFrames = 0
            self.sckSoundFrames = 0
            self.audioRoute = wantTap ? .undecided : .screenCaptureKit
            self.systemAudioVia = wantTap ? "tap" : (sckSystemAudio ? "screencapturekit" : "none")
        }
        do {
            try await newStream.startCapture()
        } catch {
            locked {
                self.stream = nil
                self.handler = nil
            }
            throw Self.mapPermission(error)
        }
        // The tap starts after the stream: creating the aggregate device
        // while ScreenCaptureKit opens the microphone failed once on a real
        // Mac (-3820). It starts in the background, since it takes 1 to 2 s
        // and the first video frame must not wait for it.
        if wantTap {
            Task.detached { [weak self] in self?.startTap(handler: handler) }
        }
        if settings.meetingAudio {
            await startMeetingStream(settings: settings, content: content, display: display)
        }
        return size
    }

    /// A second, audio-only stream that includes only the meeting apps. A
    /// filter applies to video and audio together, so the main stream cannot
    /// split them. A failure here leaves track 4 silent and the recording runs.
    private func startMeetingStream(settings: RecordingSettings, content: SCShareableContent, display: SCDisplay) async {
        let apps = content.applications.filter { app in
            settings.meetingApps.contains { app.bundleIdentifier.hasPrefix($0) }
        }
        guard !apps.isEmpty else { return }
        let config = SCStreamConfiguration()
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 3
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = Int(settings.audioSampleRate)
        config.channelCount = 2
        let meeting = SCStream(filter: SCContentFilter(display: display, including: apps, exceptingWindows: []),
                               configuration: config, delegate: nil)
        do {
            try meeting.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            try meeting.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
            locked {
                meetingStream = meeting
                meetingApps = apps.map(\.bundleIdentifier).sorted()
            }
            try await meeting.startCapture()
        } catch {
            locked {
                meetingStream = nil
                meetingApps = []
            }
        }
    }

    public func stop() async {
        let (stream, meeting, tap) = locked { () -> (SCStream?, SCStream?, SystemAudioTap?) in
            let s = (self.stream, self.meetingStream, self.tap)
            self.stream = nil
            self.tap = nil
            self.meetingStream = nil
            self.handler = nil
            return s
        }
        tap?.stop()
        try? await meeting?.stopCapture()
        try? await stream?.stopCapture()
    }

    public func snapshot(maxLongEdge: Int) async throws -> CGImage {
        let filter: SCContentFilter
        if let running = locked({ self.filter }) { filter = running } else { filter = try await makeFilter().0 }
        let size = Self.pixelSize(of: filter, maxLongEdge: maxLongEdge)
        let config = SCStreamConfiguration()
        config.width = size.width
        config.height = size.height
        config.showsCursor = false
        config.colorSpaceName = CGColorSpace.sRGB
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw Self.mapPermission(error)
        }
    }

    // MARK: System audio route

    private func startTap(handler: @escaping @Sendable (SampleBox, MediaKind) -> Void) {
        let newTap = SystemAudioTap()
        do {
            try newTap.start { [weak self] sample in
                guard let self, self.routeTapAudio(sample) else { return }
                handler(SampleBox(sample), .systemAudio)
            }
        } catch {
            locked {
                audioRoute = .screenCaptureKit
                systemAudioVia = "screencapturekit"
                problems.append("The system audio tap did not start (\(error)). System audio comes from ScreenCaptureKit, which can miss apps that already play.")
            }
            return
        }
        let keep = locked { () -> Bool in
            guard stream != nil else { return false }
            tap = newTap
            return true
        }
        if !keep { newTap.stop() }
    }

    /// True when a tap buffer goes to the recording.
    ///
    /// macOS gives a tap exact zeros, with no error, when the app lacks the
    /// System Audio Recording permission. So the tap is trusted once it
    /// delivers any sound. If it delivers only zeros for
    /// `tapSilenceLimitSeconds` while ScreenCaptureKit hears sound, the
    /// source switches to ScreenCaptureKit audio and notes a warning.
    private func routeTapAudio(_ sample: CMSampleBuffer) -> Bool {
        let route = locked { audioRoute }
        switch route {
        case .tap: return true
        case .screenCaptureKit: return false
        case .undecided: break
        }
        let sound = Self.hasSound(sample)
        let frames = Int64(CMSampleBufferGetNumSamples(sample))
        let rate = CMSampleBufferGetFormatDescription(sample)
            .flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mSampleRate } ?? 48_000
        return locked { () -> Bool in
            if sound {
                audioRoute = .tap
                return true
            }
            tapZeroFrames += frames
            // ScreenCaptureKit must have heard at least 1 s of sound, so a
            // sound that starts in both at once does not trip the switch.
            if Double(tapZeroFrames) / rate >= Self.tapSilenceLimitSeconds, Double(sckSoundFrames) / rate >= 1 {
                audioRoute = .screenCaptureKit
                systemAudioVia = "screencapturekit"
                problems.append("The system audio tap gave only silence while other apps played sound. System Audio Recording permission is probably missing (System Settings > Privacy & Security > Screen & System Audio Recording). Switched to ScreenCaptureKit audio, which can miss apps that already play.")
                return false
            }
            return true
        }
    }

    /// True when ScreenCaptureKit system audio goes to the recording.
    private func routeScreenCaptureKitAudio(_ sample: CMSampleBuffer) -> Bool {
        let route = locked { audioRoute }
        switch route {
        case .screenCaptureKit: return true
        case .tap: return false
        case .undecided:
            if Self.hasSound(sample) {
                let frames = Int64(CMSampleBufferGetNumSamples(sample))
                locked { sckSoundFrames += frames }
            }
            return false
        }
    }

    /// True when a float buffer holds any sample that is not exactly zero.
    static func hasSound(_ sample: CMSampleBuffer) -> Bool {
        guard let pcm = try? AudioBuffers.pcmBuffer(from: sample), let data = pcm.floatChannelData else {
            return true
        }
        let count = Int(pcm.frameLength)
        for c in 0..<Int(pcm.format.channelCount) {
            for i in 0..<count where data[c][i] != 0 { return true }
        }
        return false
    }

    // MARK: Stream callbacks

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                       of type: SCStreamOutputType) {
        guard CMSampleBufferIsValid(sampleBuffer) else { return }
        let (handler, meeting) = locked { (self.handler, self.meetingStream) }
        guard let handler else { return }
        if let meeting, stream === meeting {
            if type == .audio { handler(SampleBox(sampleBuffer), .meetingAudio) }
            return
        }
        switch type {
        case .screen:
            guard Self.isComplete(sampleBuffer) else { return }
            handler(SampleBox(sampleBuffer), .video)
        case .audio:
            guard routeScreenCaptureKitAudio(sampleBuffer) else { return }
            handler(SampleBox(sampleBuffer), .systemAudio)
        case .microphone:
            handler(SampleBox(sampleBuffer), .microphone)
        @unknown default:
            return
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        locked {
            guard stream === self.stream else { return }
            stopError = error
            self.stream = nil
            handler = nil
        }
    }

    // MARK: Helpers

    private func makeFilter() async throws -> (SCContentFilter, SCShareableContent, SCDisplay) {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw Self.mapPermission(error)
        }
        let wanted = displayID ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == wanted }) ?? (displayID == nil ? content.displays.first : nil) else {
            throw CaptureError.noDisplay(displayID)
        }
        let leavingOut = locked { self.leftOut }
        let windows = content.windows.map { CaptureWindows.Window(id: $0.windowID, owner: $0.owningApplication?.processID) }
        let own = CaptureWindows.inVideo(windows: windows, of: ProcessInfo.processInfo.processIdentifier, leavingOut: Set(leavingOut))
        locked { self.kept = own }
        return (Self.displayFilter(display: display, content: content, excluding: leavingOut), content, display)
    }

    /// A filter for the whole display that leaves out some windows and keeps
    /// the audio of every app.
    ///
    /// A real Mac showed that `SCContentFilter(display:excludingWindows:)`
    /// gives exact zeros for the audio of apps that already played when the
    /// stream started (Chrome in a Meet call, `afplay`); only apps that start
    /// later were heard. The app-based filter, as in Apple's sample, captures
    /// the audio of all apps. It leaves out windows by app: the apps that own
    /// an excluded window are excluded, and their other windows are added
    /// back as excepted windows.
    static func displayFilter(display: SCDisplay, content: SCShareableContent,
                              excluding windowIDs: [CGWindowID]) -> SCContentFilter {
        let windows = content.windows.map { CaptureWindows.Window(id: $0.windowID, owner: $0.owningApplication?.processID) }
        let plan = CaptureWindows.plan(windows: windows, leavingOut: Set(windowIDs))
        let apps = content.applications.filter { plan.apps.contains($0.processID) }
        let keep = content.windows.filter { plan.keep.contains($0.windowID) }
        return SCContentFilter(display: display, excludingApplications: apps, exceptingWindows: keep)
    }

    static func pixelSize(of filter: SCContentFilter, maxLongEdge: Int) -> PixelSize {
        let scale = CGFloat(filter.pointPixelScale)
        let capped = VideoSize.capped(width: Int(filter.contentRect.width * scale),
                                      height: Int(filter.contentRect.height * scale),
                                      maxLongEdge: maxLongEdge)
        return PixelSize(width: capped.width, height: capped.height)
    }

    static func isComplete(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    /// True when the microphone may be recorded now. Never waits: a start
    /// that waits for the permission prompt misses the 500 ms start budget
    /// (a real Mac waited 11 s). When nobody asked yet, this asks in the
    /// background and this recording has a silent track 3. Onboarding asks
    /// first, so a normal user never sees this.
    static func microphoneAllowed() -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            return false
        default:
            return false
        }
    }

    static func mapPermission(_ error: Error) -> Error {
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain, ns.code == SCStreamError.Code.userDeclined.rawValue {
            return CaptureError.permissionDenied("Screen Recording")
        }
        if !CGPreflightScreenCaptureAccess() { return CaptureError.permissionDenied("Screen Recording") }
        return error
    }
}
