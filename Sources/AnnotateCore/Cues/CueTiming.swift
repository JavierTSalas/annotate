import Foundation

/// When a cue plays around a recording, so that no cue is in it.
///
/// The start cue ends, and leaves the speakers, before capture starts. The stop
/// cue plays only after capture has stopped. The capture layer also leaves the
/// sound of Annotate out of the system audio track (`excludesCurrentProcessAudio`),
/// but the microphone would hear a cue from the speakers.
public enum CueTiming {
    /// The time after the end of a cue that the speakers can still play it: output latency and the room.
    public static let drainMs = 60

    /// The length of a cue in ms. Rendered once for each cue.
    public static func durationMs(_ cue: Cue) -> Int {
        lock.lock()
        defer { lock.unlock() }
        if let ms = lengths[cue] { return ms }
        let ms = CueSynth.render(cue).durationMs
        lengths[cue] = ms
        return ms
    }

    /// How long the start of capture waits after a cue begins.
    public static func waitBeforeCaptureMs(_ cue: Cue) -> Int { durationMs(cue) + drainMs }

    nonisolated(unsafe) private static var lengths: [Cue: Int] = [:]
    private static let lock = NSLock()
}
