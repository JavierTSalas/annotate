import Foundation

/// A meeting app, such as Google Meet. Each provider has one stable id.
public struct MeetingProviderID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }

    public static let googleMeet = MeetingProviderID("google_meet")

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    public var description: String { rawValue }
}

/// One person of a meeting.
public struct MeetingParticipant: Codable, Sendable, Equatable {
    /// Where the name came from.
    public enum Source: String, Codable, Sendable {
        /// An invitee of the calendar event. The person may not have joined.
        case calendar
        /// Read from the meeting app while it ran.
        case app
        /// Typed by a person.
        case manual
    }

    public var name: String?
    public var email: String?
    public var source: Source
    public var organizer: Bool?
    /// Calendar answer: `accepted`, `declined`, `tentative` or `needsAction`.
    public var response: String?
    /// True for the person who recorded the session.
    public var isSelf: Bool?

    public init(name: String? = nil, email: String? = nil, source: Source, organizer: Bool? = nil,
                response: String? = nil, isSelf: Bool? = nil) {
        self.name = name
        self.email = email
        self.source = source
        self.organizer = organizer
        self.response = response
        self.isSelf = isSelf
    }

    /// The name to show: the display name, else the email, else "Unknown".
    public var label: String { name ?? email ?? "Unknown" }
}

/// The meeting that a session recorded. `session.json` key `meeting`.
public struct MeetingInfo: Codable, Sendable, Equatable {
    public var provider: MeetingProviderID
    /// For people, for example "Google Meet".
    public var providerName: String
    /// The meeting title: from the calendar event, else from the app window.
    public var title: String?
    /// The provider's meeting code, for example `abc-defg-hij` for Meet.
    public var code: String?
    /// The join link.
    public var url: String?
    /// Bundle id of the app that ran the meeting, for example `com.google.Chrome`.
    public var app: String?
    /// When Annotate first saw the meeting.
    public var startedAt: UTCStamp?
    /// When the meeting window closed.
    public var endedAt: UTCStamp?
    /// Calendar event id, when the meeting matched an event.
    public var calendarEventId: String?
    /// Scheduled times of the calendar event.
    public var scheduledStart: UTCStamp?
    public var scheduledEnd: UTCStamp?
    public var participants: [MeetingParticipant]

    public init(provider: MeetingProviderID, providerName: String, title: String? = nil, code: String? = nil,
                url: String? = nil, app: String? = nil, startedAt: UTCStamp? = nil, endedAt: UTCStamp? = nil,
                calendarEventId: String? = nil, scheduledStart: UTCStamp? = nil, scheduledEnd: UTCStamp? = nil,
                participants: [MeetingParticipant] = []) {
        self.provider = provider
        self.providerName = providerName
        self.title = title
        self.code = code
        self.url = url
        self.app = app
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.calendarEventId = calendarEventId
        self.scheduledStart = scheduledStart
        self.scheduledEnd = scheduledEnd
        self.participants = participants
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(MeetingProviderID.self, forKey: .provider)
        providerName = try c.decodeIfPresent(String.self, forKey: .providerName) ?? provider.rawValue
        title = try c.decodeIfPresent(String.self, forKey: .title)
        code = try c.decodeIfPresent(String.self, forKey: .code)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        app = try c.decodeIfPresent(String.self, forKey: .app)
        startedAt = try c.decodeIfPresent(UTCStamp.self, forKey: .startedAt)
        endedAt = try c.decodeIfPresent(UTCStamp.self, forKey: .endedAt)
        calendarEventId = try c.decodeIfPresent(String.self, forKey: .calendarEventId)
        scheduledStart = try c.decodeIfPresent(UTCStamp.self, forKey: .scheduledStart)
        scheduledEnd = try c.decodeIfPresent(UTCStamp.self, forKey: .scheduledEnd)
        participants = try c.decodeIfPresent([MeetingParticipant].self, forKey: .participants) ?? []
    }

    /// Two observations are the same meeting when the provider and the code
    /// match. Without a code, the app must match.
    public func isSameMeeting(as other: MeetingInfo) -> Bool {
        guard provider == other.provider else { return false }
        if let a = code, let b = other.code { return a == b }
        if code != nil || other.code != nil { return true }
        return app == other.app
    }

    /// Fills the facts that this value lacks from `other`. Facts that this
    /// value has win, so a calendar title is not replaced by a window title.
    public func filling(from other: MeetingInfo) -> MeetingInfo {
        var m = self
        m.title = title ?? other.title
        m.code = code ?? other.code
        m.url = url ?? other.url
        m.app = app ?? other.app
        m.startedAt = startedAt ?? other.startedAt
        m.endedAt = endedAt ?? other.endedAt
        m.calendarEventId = calendarEventId ?? other.calendarEventId
        m.scheduledStart = scheduledStart ?? other.scheduledStart
        m.scheduledEnd = scheduledEnd ?? other.scheduledEnd
        if participants.isEmpty { m.participants = other.participants }
        return m
    }
}
