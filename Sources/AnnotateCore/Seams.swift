import Foundation

// The seams between the workstreams. Each layer depends on AnnotateCore and
// on these protocols, never on another layer. The app wires them together.

/// The one monotonic clock of a session.
///
/// Pen events, video frames and audio buffers must all use this clock, so
/// that one `ClockAnchor` converts each of them to UTC. On macOS the value
/// has the same time base as `NSEvent.timestamp` and as the presentation
/// times of ScreenCaptureKit sample buffers (host time).
public enum MonotonicClock {
    public static func nowMs() -> Int64 {
        Int64((ProcessInfo.processInfo.systemUptime * 1000).rounded())
    }

    /// Reads both clocks together. Call it once per session.
    public static func anchor() -> ClockAnchor {
        ClockAnchor(utc: .now(), monotonicMs: nowMs())
    }
}

/// Capture layer: gives the screen as it is now.
public protocol FrameProviding: Sendable {
    /// PNG data of the display, ink included. The app writes it to
    /// `SessionStore.pendingFrameURL(token:)` for a `captureFrame` effect.
    func currentFramePNG() async throws -> Data
}

/// Speech layer: turns one audio file into timed segments.
public protocol AudioTranscribing: Sendable {
    /// - Parameters:
    ///   - audioFile: one audio track of a recording.
    ///   - speaker: `.me` for the microphone track, `.others` for system audio.
    ///   - recordingStartedAt: UTC of the first video frame. Segment times
    ///     are this value plus the position in the audio.
    func transcribe(audioFile: URL, speaker: Speaker,
                    recordingStartedAt: UTCStamp) async throws -> [TranscriptSegment]
}

/// Sync layer: copies a finished session folder to its destination.
public protocol SessionSyncing: Sendable {
    /// Uploads or copies the folder. Reports progress from 0 to 1.
    /// Returns a link to the synced folder when the destination has one.
    func sync(sessionFolder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL?
}

/// Meetings layer: what the Mac shows now, windows, tabs and microphone use.
/// The macOS implementation is `SystemMeetingSignalSource` in AnnotateMeetings.
public protocol MeetingSignalSource: Sendable {
    func snapshot() async -> MeetingSnapshot
}

/// Adds facts to a detected meeting, such as the calendar title and the
/// invitees. `GoogleCalendarEnricher` is one implementation.
public protocol MeetingEnriching: Sendable {
    /// - Parameter at: the time of the call, to find the calendar event.
    func enrich(_ meeting: MeetingInfo, at: UTCStamp) async throws -> MeetingInfo
}
