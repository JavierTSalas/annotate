import Foundation

/// Polls a `MeetingSignalSource` and streams meeting events.
///
/// The app starts one monitor when `AnnotateSettings.meetingRecording` is
/// not `off`, and passes each event to `MeetingAdvisor`.
public final class MeetingMonitor: Sendable {
    public let source: any MeetingSignalSource
    public let intervalMs: Int64
    public let config: MeetingDetector.Config
    public let providers: [any MeetingProvider]

    public init(source: any MeetingSignalSource, intervalMs: Int64 = 2_000,
                config: MeetingDetector.Config = .init(),
                providers: [any MeetingProvider] = MeetingProviders.all) {
        self.source = source
        self.intervalMs = intervalMs
        self.config = config
        self.providers = providers
    }

    /// Events until the stream is cancelled. Each loop reads one snapshot.
    public func events(anchor: ClockAnchor = MonotonicClock.anchor()) -> AsyncStream<MeetingEvent> {
        let source = self.source, intervalMs = self.intervalMs
        let config = self.config, providers = self.providers
        return AsyncStream { continuation in
            let task = Task {
                var detector = MeetingDetector(providers: providers, config: config, anchor: anchor)
                while !Task.isCancelled {
                    let snapshot = await source.snapshot()
                    for event in detector.observe(snapshot) { continuation.yield(event) }
                    try? await Task.sleep(nanoseconds: UInt64(max(50, intervalMs)) * 1_000_000)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// A source that replays snapshots, for tests and `annotate meetings replay`.
public actor ScriptedMeetingSignalSource: MeetingSignalSource {
    private var snapshots: [MeetingSnapshot]
    private var last: MeetingSnapshot?

    public init(_ snapshots: [MeetingSnapshot]) {
        self.snapshots = snapshots
    }

    /// The next snapshot. After the last one, the last one again.
    public func snapshot() async -> MeetingSnapshot {
        if !snapshots.isEmpty { last = snapshots.removeFirst() }
        return last ?? MeetingSnapshot(atMs: 0, signals: [])
    }
}
