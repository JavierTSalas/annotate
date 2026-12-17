import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Matches a running meeting to its Google Calendar event, for the title
/// and the invitees.
///
/// Scope: `calendar.events.readonly`. Annotate reads the events of the
/// primary calendar around the meeting time, and only for that match.
public enum GoogleCalendar {
    public static let scope = "https://www.googleapis.com/auth/calendar.events.readonly"
    static let eventsEndpoint = "https://www.googleapis.com/calendar/v3/calendars/primary/events"

    public struct Attendee: Decodable, Sendable, Equatable {
        public var email: String?
        public var displayName: String?
        public var organizer: Bool?
        public var `self`: Bool?
        /// A meeting room.
        public var resource: Bool?
        public var responseStatus: String?
    }

    public struct EventTime: Decodable, Sendable, Equatable {
        public var dateTime: String?
        /// All-day events have a date and no time.
        public var date: String?
    }

    public struct EntryPoint: Decodable, Sendable, Equatable {
        public var entryPointType: String?
        public var uri: String?
    }

    public struct ConferenceData: Decodable, Sendable, Equatable {
        public var conferenceId: String?
        public var entryPoints: [EntryPoint]?
    }

    public struct Event: Decodable, Sendable, Equatable {
        public var id: String
        public var status: String?
        public var summary: String?
        public var description: String?
        public var location: String?
        public var hangoutLink: String?
        public var start: EventTime?
        public var end: EventTime?
        public var attendees: [Attendee]?
        public var conferenceData: ConferenceData?

        public var startStamp: UTCStamp? { start?.dateTime.flatMap(GoogleCalendar.parseTime) }
        public var endStamp: UTCStamp? { end?.dateTime.flatMap(GoogleCalendar.parseTime) }

        /// Every text of the event that can hold a join link.
        var linkTexts: [String] {
            [hangoutLink, conferenceData?.conferenceId.map { "meet.google.com/\($0)" }, location, description]
                .compactMap { $0 } + (conferenceData?.entryPoints ?? []).compactMap(\.uri)
        }
    }

    struct EventList: Decodable { var items: [Event]? }

    // MARK: Request and response

    /// Events from `windowMs` before `at` to `windowMs` after it.
    public static func eventsRequest(around at: UTCStamp, windowMs: Int64 = 3 * 3_600_000,
                                     accessToken: String) -> URLRequest {
        var comps = URLComponents(string: eventsEndpoint)!
        comps.queryItems = [
            URLQueryItem(name: "timeMin", value: at.advanced(byMilliseconds: -windowMs).rfc3339),
            URLQueryItem(name: "timeMax", value: at.advanced(byMilliseconds: windowMs).rfc3339),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "orderBy", value: "startTime"),
            URLQueryItem(name: "maxResults", value: "100"),
        ]
        var request = URLRequest(url: comps.url!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    public static func parseEvents(_ data: Data) throws -> [Event] {
        try JSONDecoder().decode(EventList.self, from: data).items ?? []
    }

    /// RFC 3339 with any offset, for example `2026-12-17T10:00:00-08:00`.
    public static func parseTime(_ text: String) -> UTCStamp? {
        if let z = UTCStamp(text) { return z }
        guard text.count >= 25 else { return nil }
        let offset = text.suffix(6)
        let sign: Int64
        switch offset.first {
        case "+": sign = 1
        case "-": sign = -1
        default: return nil
        }
        let hm = offset.dropFirst().split(separator: ":")
        guard hm.count == 2, let h = Int64(hm[0]), let m = Int64(hm[1]) else { return nil }
        var base = String(text.dropLast(6))
        // Keep three fraction digits, or none.
        if let dot = base.firstIndex(of: ".") {
            let fraction = base[base.index(after: dot)...]
            base = String(base[..<dot]) + "." + String((fraction + "000").prefix(3))
        }
        guard let local = UTCStamp(base + "Z") else { return nil }
        return local.advanced(byMilliseconds: -sign * (h * 60 + m) * 60_000)
    }

    // MARK: Match

    /// The event of a meeting. First by meeting code. Without a code, by a
    /// title that equals the event summary. A cancelled event never matches.
    /// Among several, the one whose start is nearest to `at`.
    public static func bestEvent(for meeting: MeetingInfo, in events: [Event], at: UTCStamp,
                                 provider: any MeetingProvider) -> Event? {
        let live = events.filter { $0.status != "cancelled" }
        let byCode: [Event]
        if let code = meeting.code {
            byCode = live.filter { e in e.linkTexts.contains { provider.meetingCode(inText: $0) == code } }
        } else {
            byCode = []
        }
        var pool = byCode
        if pool.isEmpty, let title = meeting.title {
            pool = live.filter { $0.summary?.caseInsensitiveCompare(title) == .orderedSame }
        }
        return pool.min { distance($0, at) < distance($1, at) }
    }

    private static func distance(_ e: Event, _ at: UTCStamp) -> Int64 {
        guard let s = e.startStamp else { return .max }
        return abs(s.milliseconds(since: at))
    }

    /// The meeting with the event's title, times and invitees. Rooms are left out.
    public static func enrich(_ meeting: MeetingInfo, with event: Event) -> MeetingInfo {
        var m = meeting
        if let s = event.summary, !s.isEmpty { m.title = s }
        m.calendarEventId = event.id
        m.scheduledStart = event.startStamp
        m.scheduledEnd = event.endStamp
        let people = (event.attendees ?? []).filter { $0.resource != true }
        if !people.isEmpty {
            m.participants = people.map {
                MeetingParticipant(name: $0.displayName, email: $0.email, source: .calendar,
                                   organizer: $0.organizer == true ? true : nil,
                                   response: $0.responseStatus, isSelf: $0.`self` == true ? true : nil)
            }
        }
        return m
    }
}

/// Reads the calendar through any HTTP client and token source. The Drive
/// layer supplies both, so that one Google sign-in serves Drive and Calendar.
public struct GoogleCalendarEnricher: MeetingEnriching {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, Int)

    public let accessToken: @Sendable () async throws -> String
    public let fetch: Fetch

    public init(accessToken: @escaping @Sendable () async throws -> String, fetch: @escaping Fetch) {
        self.accessToken = accessToken
        self.fetch = fetch
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case http(Int)
        public var description: String {
            switch self {
            case .http(403): return "Google Calendar refused the request. Sign in again to grant calendar access."
            case .http(let s): return "Google Calendar answered HTTP \(s)."
            }
        }
    }

    public func enrich(_ meeting: MeetingInfo, at: UTCStamp) async throws -> MeetingInfo {
        guard let provider = MeetingProviders.provider(meeting.provider) else { return meeting }
        let request = GoogleCalendar.eventsRequest(around: at, accessToken: try await accessToken())
        let (data, status) = try await fetch(request)
        guard (200..<300).contains(status) else { throw Failure.http(status) }
        let events = try GoogleCalendar.parseEvents(data)
        guard let event = GoogleCalendar.bestEvent(for: meeting, in: events, at: at, provider: provider) else {
            return meeting
        }
        return GoogleCalendar.enrich(meeting, with: event)
    }
}
