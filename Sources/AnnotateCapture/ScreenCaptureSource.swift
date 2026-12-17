import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

/// The real screen: one ScreenCaptureKit stream for one display.
///
/// - Excludes the given windows (the floating bar and the wheel), so they
///   are not in the recording. The ink overlay is not excluded.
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
    private var stopError: Error?
    private var tap: SystemAudioTap?
    private var systemAudioVia = "none"


    /// - Parameters:
    ///   - displayID: the display to record. `nil`: the main display.
    ///   - excludedWindowIDs: windows to leave out of the video.
    ///   - microphoneDeviceID: an `AVCaptureDevice.uniqueID`. `nil`: the system default.
    public init(displayID: CGDirectDisplayID? = nil, excludedWindowIDs: [CGWindowID] = [],
                microphoneDeviceID: String? = nil) {
        self.displayID = displayID
        self.excludedWindowIDs = excludedWindowIDs
        self.microphoneDeviceID = microphoneDeviceID
    }

    /// Bundle ids whose audio goes to the meeting track, after `start`.
    public var meetingAppsCaptured: [String] { locked { meetingApps } }

    /// Where system audio comes from after `start`: "tap" (Core Audio
    /// process tap), "screencapturekit" (fallback) or "none".
    public var systemAudioSource: String { locked { systemAudioVia } }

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

        // System audio from a Core Audio tap; ScreenCaptureKit audio only
        // when the tap cannot start. See `SystemAudioTap`.
        var systemTap: SystemAudioTap?
        if settings.systemAudio, settings.systemAudioTap {
            let newTap = SystemAudioTap()
            do {
                try newTap.start { sample in handler(SampleBox(sample), .systemAudio) }
                systemTap = newTap
            } catch {
                FileHandle.standardError.write(Data("annotate: \(error); using ScreenCaptureKit system audio\n".utf8))
            }
        }
        let sckSystemAudio = settings.systemAudio && systemTap == nil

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
            self.tap = systemTap
            self.systemAudioVia = systemTap != nil ? "tap" : (sckSystemAudio ? "screencapturekit" : "none")
        }
        do {
            try await newStream.startCapture()
        } catch {
            locked {
                self.stream = nil
                self.handler = nil
                self.tap = nil
            }
            systemTap?.stop()
            throw Self.mapPermission(error)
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
        return (Self.displayFilter(display: display, content: content, excluding: excludedWindowIDs), content, display)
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
        let excluded = Set(windowIDs)
        let owners = Set(content.windows.filter { excluded.contains($0.windowID) }
            .compactMap { $0.owningApplication?.processID })
        let apps = content.applications.filter { owners.contains($0.processID) }
        let keep = content.windows.filter { window in
            guard let pid = window.owningApplication?.processID else { return false }
            return owners.contains(pid) && !excluded.contains(window.windowID)
        }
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
