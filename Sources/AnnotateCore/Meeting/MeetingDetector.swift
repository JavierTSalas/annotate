import Foundation

/// What the Mac shows at one instant. The macOS layer builds it every
/// couple of seconds. Tests build it by hand.
public struct MeetingSnapshot: Codable, Sendable, Equatable {
    /// `MonotonicClock.nowMs()` when the snapshot was read.
    public var atMs: Int64
    public var signals: [MeetingSignal]
    /// Bundle ids of the processes that record from a microphone now.
    /// Nil when the Mac cannot tell.
    public var microphoneUsers: [String]?

    public init(atMs: Int64, signals: [MeetingSignal], microphoneUsers: [String]? = nil) {
        self.atMs = atMs
        self.signals = signals
        self.microphoneUsers = microphoneUsers
    }
}

/// A change of the running meeting.
public struct MeetingEvent: Codable, Sendable, Equatable {
    public enum Kind: String, Sendable, Codable {
        /// A call runs. Offer to record.
        case started
        /// New facts about the same call, for example its title.
        case updated
        /// The call window closed.
        case ended
    }

    public var kind: Kind
    public var meeting: MeetingInfo
    public var atMs: Int64
    /// The window that shows the call now, when it is known. It changes
    /// when the call moves to another window (`updated`).
    public var windowID: UInt32?

    enum CodingKeys: String, CodingKey {
        case kind, meeting, atMs
        case windowID = "windowId"
    }

    public init(kind: Kind, meeting: MeetingInfo, atMs: Int64, windowID: UInt32? = nil) {
        self.windowID = windowID
        self.kind = kind
        self.meeting = meeting
        self.atMs = atMs
    }
}

/// Turns snapshots into meeting events. Pure: no clock, no I/O.
///
/// Rules:
/// - A call starts when a provider matches a window or tab, and the app of
///   that window records the microphone (or its title says so), for
///   `startStableMs`. A Meet lobby with the microphone off is not a call.
/// - A started call stays while its app still records the microphone, or
///   its window title says it records. Switching to another tab keeps the
///   call. When the Mac cannot tell who records, a visible page keeps it.
/// - A call ends when neither is true for `endGraceMs`.
public struct MeetingDetector: Sendable {
    public struct Config: Sendable, Equatable {
        public var startStableMs: Int64 = 3_000
        public var endGraceMs: Int64 = 15_000
        /// When the Mac cannot tell who uses the microphone, start on the
        /// page alone.
        public var startWithoutMicrophoneInfo: Bool = true

        public init(startStableMs: Int64 = 3_000, endGraceMs: Int64 = 15_000,
                    startWithoutMicrophoneInfo: Bool = true) {
            self.startStableMs = startStableMs
            self.endGraceMs = endGraceMs
            self.startWithoutMicrophoneInfo = startWithoutMicrophoneInfo
        }
    }

    public let providers: [any MeetingProvider]
    public let config: Config
    /// Converts snapshot times to UTC for `MeetingInfo.startedAt` and `endedAt`.
    public let anchor: ClockAnchor

    /// The call that runs now.
    public private(set) var current: MeetingInfo?
    /// The window of the running call, last seen.
    public private(set) var currentWindowID: UInt32?
    private var candidateWindowID: UInt32?
    private var candidate: MeetingInfo?
    private var candidateSinceMs: Int64 = 0
    private var lastSeenMs: Int64 = 0

    public init(providers: [any MeetingProvider] = MeetingProviders.all, config: Config = Config(),
                anchor: ClockAnchor = MonotonicClock.anchor()) {
        self.providers = providers
        self.config = config
        self.anchor = anchor
    }

    public mutating func observe(_ snapshot: MeetingSnapshot) -> [MeetingEvent] {
        let matches = MeetingProviders.matches(in: snapshot.signals, providers: providers)
        let now = snapshot.atMs
        var events: [MeetingEvent] = []

        if let running = current {
            let seen = matches.filter { $0.meeting.isSameMeeting(as: running) }
            let appRecords = running.app.map { app in
                snapshot.microphoneUsers.map { BrowserCatalog.anyProcess($0, carriesAudioOf: app) } ?? false
            } ?? false
            // After "Leave call" the Meet page can keep its code in the title,
            // so a visible page alone keeps the call only when the Mac cannot
            // tell who records the microphone.
            let pageSaysLive = seen.contains { $0.capturingMedia }
                || (snapshot.microphoneUsers == nil && !seen.isEmpty)
            if pageSaysLive || appRecords {
                lastSeenMs = now
                // Facts that appear later, such as a renamed tab, fill the gaps.
                let updated = seen.map(\.meeting).reduce(running) { $0.filling(from: $1) }
                let window = Self.best(seen)?.windowID ?? currentWindowID
                if updated != running || window != currentWindowID {
                    current = updated
                    currentWindowID = window
                    events.append(MeetingEvent(kind: .updated, meeting: updated, atMs: now, windowID: window))
                }
                return events
            }
            if now - lastSeenMs < config.endGraceMs { return events }
            var ended = running
            ended.endedAt = anchor.utc(atMonotonicMs: lastSeenMs)
            current = nil
            candidate = nil
            events.append(MeetingEvent(kind: .ended, meeting: ended, atMs: now, windowID: currentWindowID))
            currentWindowID = nil
            // Fall through: another call may already be running.
        }

        let live = matches.filter { isLive($0, snapshot: snapshot) }
        guard let best = Self.best(live) else {
            candidate = nil
            return events
        }
        if let c = candidate, c.isSameMeeting(as: best.meeting) {
            candidate = c.filling(from: best.meeting)
            candidateWindowID = best.windowID ?? candidateWindowID
        } else {
            candidateWindowID = best.windowID
            candidate = best.meeting
            candidateSinceMs = now
        }
        if now - candidateSinceMs >= config.startStableMs, var started = candidate {
            started.startedAt = anchor.utc(atMonotonicMs: candidateSinceMs)
            current = started
            currentWindowID = candidateWindowID
            lastSeenMs = now
            candidate = nil
            events.append(MeetingEvent(kind: .started, meeting: started, atMs: now, windowID: currentWindowID))
        }
        return events
    }

    /// Clears the running call, for example when the person dismisses it.
    public mutating func reset() {
        current = nil
        currentWindowID = nil
        candidate = nil
    }

    private func isLive(_ match: MeetingMatch, snapshot: MeetingSnapshot) -> Bool {
        if match.capturingMedia { return true }
        guard let users = snapshot.microphoneUsers else { return config.startWithoutMicrophoneInfo }
        guard let app = match.meeting.app else { return false }
        return BrowserCatalog.anyProcess(users, carriesAudioOf: app)
    }

    /// Prefers a match with a code, then one with a title.
    static func best(_ matches: [MeetingMatch]) -> MeetingMatch? {
        matches.max { score($0) < score($1) }
    }

    private static func score(_ m: MeetingMatch) -> Int {
        (m.meeting.code != nil ? 4 : 0) + (m.meeting.title != nil ? 2 : 0) + (m.capturingMedia ? 1 : 0)
    }
}
