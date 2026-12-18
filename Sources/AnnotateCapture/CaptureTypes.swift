import AnnotateCore
import CoreMedia
import Foundation

/// Version marker of the capture layer.
public enum AnnotateCapture {
    public static let isImplemented = true
}

/// The kind of media that a capture source delivers.
public enum MediaKind: String, Sendable, CaseIterable {
    case video
    case systemAudio = "system_audio"
    case microphone
    /// Audio of the meeting app alone.
    case meetingAudio = "meeting_audio"
}

/// Carries a sample buffer across a queue hop.
///
/// Core Media buffers are immutable after creation and safe to read from
/// any thread. The box only tells the compiler so.
public struct SampleBox: @unchecked Sendable {
    public let buffer: CMSampleBuffer
    public init(_ buffer: CMSampleBuffer) { self.buffer = buffer }
}

/// Video codec of a recording.
public enum VideoCodec: String, Sendable, Codable, CaseIterable {
    case hevc
    case h264

    /// The value for `Recording.codec` in `session.json`.
    public var manifestName: String { rawValue }
}

/// Settings of one recording.
public struct RecordingSettings: Sendable, Equatable {
    /// Frames per second. The design value is 30.
    public var framesPerSecond: Int = 30
    /// The long edge of the video is at most this many pixels.
    public var maxLongEdge: Int = 2560
    /// Codecs to try, in order. The first one that the encoder accepts wins.
    public var codecs: [VideoCodec] = [.hevc, .h264]
    /// Average video bit rate in bits per second. `nil`: chosen from the size.
    public var videoBitRate: Int?
    /// Sample rate of each audio track in the file.
    public var audioSampleRate: Double = 48_000
    /// AAC bit rate of the mix (track 1), stereo.
    public var audioBitRate: Int = 128_000
    /// AAC bit rate of system audio and the meeting app (stereo sources).
    public var sourceAudioBitRate: Int = 96_000
    /// AAC bit rate of the microphone (mono, speech).
    public var microphoneBitRate: Int = 64_000
    /// Seconds between full frames. A screen changes little, so a long
    /// interval saves much space. Seeking stays exact; it decodes from the
    /// last full frame.
    public var keyFrameIntervalSeconds: Double = 10
    /// Let the encoder use B-frames. Smaller files at the same quality.
    public var allowFrameReordering: Bool = true
    /// Keep a lossless copy of each source (system, microphone, meeting) in
    /// `raw/` beside the video, for the transcript. 48 kHz float LPCM in CAF.
    /// Sample 0 is video frame 0, on the same timeline as the MP4 tracks.
    /// The transcriber deletes `raw/` when it is done.
    public var keepRawAudio: Bool = true
    /// A killed recording plays up to the last fragment. Smaller is safer and
    /// costs a few bytes per fragment. AVAssetWriter writes the first `moov`
    /// only after one interval: a crash before then leaves no index, and only
    /// the raw audio survives. A Mac test (18 Dec) showed the first `moov` at
    /// about 2.5 s with 2 s and 1.7 s with 1 s; a crash at 2.6 s lost the video.
    public var fragmentIntervalSeconds: Double = 1
    /// Record system audio (track 2, and in the mix on track 1).
    public var systemAudio: Bool = true
    /// Take system audio from a Core Audio process tap. Off: ScreenCaptureKit
    /// audio, which a real Mac showed misses apps that already play.
    public var systemAudioTap: Bool = true
    /// Record the microphone (track 3, and in the mix on track 1).
    public var microphone: Bool = true
    /// Record the meeting app alone on track 4. Off by default: track 2
    /// already holds the meeting, and track 4 only helps when other apps
    /// play sound during a call.
    public var meetingAudio: Bool = false
    /// Bundle id prefixes of meeting apps. Helper processes match too,
    /// for example `com.google.Chrome.helper`.
    public var meetingApps: [String] = RecordingSettings.defaultMeetingApps

    /// Browsers and meeting apps. Google Meet runs in a browser or as a
    /// Chrome web app (`com.google.Chrome.app.*`).
    public static let defaultMeetingApps = [
        "com.google.Chrome", "com.apple.Safari", "com.apple.WebKit", "company.thebrowser.Browser",
        "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.Browser",
        "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams",
    ]

    public init() {}

    /// The recording part of the user settings.
    public init(_ settings: AnnotateSettings) {
        self.init()
        framesPerSecond = max(1, settings.framesPerSecond)
        maxLongEdge = max(320, settings.maxLongEdgePx)
        systemAudio = settings.recordSystemAudio
        microphone = settings.recordMicrophone
        keepRawAudio = settings.transcribeAfterRecording
    }

    /// AAC bit rate of one track.
    public func audioBitRate(for source: AudioTrack.Source) -> Int {
        switch source {
        case .mix: return audioBitRate
        case .system, .meeting: return sourceAudioBitRate
        case .microphone: return microphoneBitRate
        }
    }

    /// Rewrite the file after stop with its index first, so a browser
    /// `<video>` element seeks well. The fragmented file is kept only while
    /// recording.
    public var optimizeAfterStop: Bool = true

    /// The audio tracks that `session.json` lists for these settings:
    /// `AudioTrack.standard` (mix, system, microphone), then the meeting app
    /// when `meetingAudio` is on. Every listed track is in the file. A source
    /// that delivers nothing writes silence, so track numbers never move.
    public var audioTracks: [AudioTrack] {
        var tracks = AudioTrack.standard
        if meetingAudio { tracks.append(AudioTrack(index: tracks.count + 1, source: .meeting)) }
        return tracks
    }

    /// The capture source that feeds a track. Nil for the mix.
    public static func kind(for source: AudioTrack.Source) -> MediaKind? {
        switch source {
        case .mix: return nil
        case .system: return .systemAudio
        case .microphone: return .microphone
        case .meeting: return .meetingAudio
        }
    }

    /// Video bit rate for a frame size: about 0.07 bits per pixel per frame.
    /// 2560 x 1440 at 30 fps gives about 7.7 Mbit/s for HEVC.
    public func bitRate(width: Int, height: Int, codec: VideoCodec) -> Int {
        if let videoBitRate { return videoBitRate }
        let bpp = codec == .hevc ? 0.07 : 0.1
        return max(1_000_000, Int(Double(width * height * framesPerSecond) * bpp))
    }
}

public enum CaptureError: Error, CustomStringConvertible, Equatable {
    case permissionDenied(String)
    case noDisplay(UInt32?)
    case alreadyRunning
    case notRunning
    case noFrames
    case encoderUnavailable([String])
    case writer(String)
    case image(String)

    public var description: String {
        switch self {
        case .permissionDenied(let what):
            return "\(what) permission is not granted. Open System Settings > Privacy & Security."
        case .noDisplay(let id?): return "Display \(id) is not connected"
        case .noDisplay(nil): return "No display is connected"
        case .alreadyRunning: return "A recording is already running"
        case .notRunning: return "No recording is running"
        case .noFrames: return "The capture source delivered no video frame"
        case .encoderUnavailable(let tried): return "No video encoder accepts the settings. Tried: \(tried.joined(separator: ", "))"
        case .writer(let message): return "The recording writer failed: \(message)"
        case .image(let message): return "Cannot make the image: \(message)"
        }
    }
}

/// Pixel size math for the video.
public enum VideoSize {
    /// Scales `width` x `height` so the long edge is at most `maxLongEdge`.
    /// Keeps the aspect ratio. Both results are even, as the encoders need.
    public static func capped(width: Int, height: Int, maxLongEdge: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (2, 2) }
        let long = max(width, height)
        let scale = long > maxLongEdge ? Double(maxLongEdge) / Double(long) : 1
        func even(_ v: Double) -> Int { max(2, Int((v / 2).rounded()) * 2) }
        return (even(Double(width) * scale), even(Double(height) * scale))
    }
}

/// Host time, the clock of ScreenCaptureKit buffers and of `MonotonicClock`.
public enum HostTime {
    /// Milliseconds of a presentation time stamp on the host time clock.
    public static func milliseconds(_ time: CMTime) -> Int64 {
        Int64((CMTimeGetSeconds(time) * 1000).rounded())
    }

    /// The host time clock now.
    public static func now() -> CMTime {
        CMClockGetTime(CMClockGetHostTimeClock())
    }
}
