import AnnotateCore
import CoreGraphics
import Foundation

/// `FrameProviding` for the app: the newest recorded frame, or a one-shot
/// capture when no recording runs.
///
/// The recorded frame is the frame that is in the video, so the screenshot
/// of a moment matches the video at `video_offset_ms`.
public final class CaptureFrameProvider: FrameProviding, @unchecked Sendable {
    private let source: CaptureSource
    private let lock = NSLock()
    private var recorder: ScreenRecorder?
    public let maxLongEdge: Int

    public init(source: CaptureSource, recorder: ScreenRecorder? = nil, maxLongEdge: Int = 2560) {
        self.source = source
        self.recorder = recorder
        self.maxLongEdge = maxLongEdge
    }

    /// Sets the recorder whose frames to use. `nil`: one-shot captures only.
    public func attach(_ recorder: ScreenRecorder?) {
        lock.lock()
        self.recorder = recorder
        lock.unlock()
    }

    private func currentRecorder() -> ScreenRecorder? {
        lock.lock()
        defer { lock.unlock() }
        return recorder
    }

    public func currentFramePNG() async throws -> Data {
        if let pixels = currentRecorder()?.currentFrame() {
            return try ImageEncoding.png(ImageEncoding.cgImage(from: pixels))
        }
        return try ImageEncoding.png(try await source.snapshot(maxLongEdge: maxLongEdge))
    }
}
