import CoreGraphics
import CoreMedia
import Foundation

/// Pixel size of a video frame.
public struct PixelSize: Sendable, Equatable, Codable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// A source of video frames and audio buffers.
///
/// `ScreenCaptureSource` is the real screen. `SyntheticCaptureSource` makes
/// frames and tones with no permission, for CI and for `--synthetic`.
///
/// All sample times are on the host time clock, the clock of
/// `MonotonicClock` and of `NSEvent.timestamp`.
public protocol CaptureSource: AnyObject, Sendable {
    /// A short name for logs and for `annotate doctor`.
    var name: String { get }

    /// Starts delivery. The handler gets complete video frames and audio
    /// buffers, from any thread, until `stop` returns.
    /// - Returns: the pixel size of the video frames.
    func start(settings: RecordingSettings,
               handler: @escaping @Sendable (SampleBox, MediaKind) -> Void) async throws -> PixelSize

    /// Stops delivery. Safe to call when not started.
    func stop() async

    /// One frame of the display now, with no recording. Used for moments when
    /// no recording runs.
    func snapshot(maxLongEdge: Int) async throws -> CGImage

    /// Problems found while recording, for the report. Empty by default.
    var warnings: [String] { get }

    /// Where system audio came from: "tap", "screencapturekit", "none", or
    /// nil for a source that does not say (the synthetic one).
    var systemAudioRoute: String? { get }
}

extension CaptureSource {
    public var warnings: [String] { [] }
    public var systemAudioRoute: String? { nil }
}
