import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One row of the sessions calendar: a calendar event, a recorded session,
/// or both when they are the same meeting.
public struct CalendarItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var start: UTCStamp
    public var end: UTCStamp
    /// The calendar event id. Nil for a session with no event.
    public var eventId: String?
    /// The join link of the event.
    public var joinURL: String?
    public var meetingCode: String?
    public var people: [LibraryPerson]
    /// The sessions that recorded this meeting, newest first.
    public var sessionIds: [String]
    /// The event was declined by the person.
    public var declined: Bool

    public var isRecorded: Bool { !sessionIds.isEmpty }
}

/// Reads Google Calendar events for a time range and joins them with the
/// sessions of the library.
public enum MeetingCalendar {
    /// A session joins an event by time when it starts at most this long
    /// before the event, or while the event runs.
    public static let earlySlackMs: Int64 = 15 * 60_000

    /// The events request for `[from, to)`, one page.
    public static func eventsRequest(from: UTCStamp, to: UTCStamp, pageToken: String? = nil,
                                     accessToken: String) -> URLRequest {
        var comps = URLComponents(string: GoogleCalendar.eventsEndpoint)!
        comps.queryItems = [
            URLQueryItem(name: "timeMin", value: from.rfc3339),
            URLQueryItem(name: "timeMax", value: to.rfc3339),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "orderBy", value: "startTime"),
            URLQueryItem(name: "maxResults", value: "250"),
        ] + (pageToken.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
        var request = URLRequest(url: comps.url!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    struct Page: Decodable {
        var items: [GoogleCalendar.Event]?
        var nextPageToken: String?
    }

    public struct Failure: Error, Equatable, CustomStringConvertible {
        public var status: Int
        public var description: String {
            status == 401 || status == 403
                ? "Google Calendar refused the request. Connect the calendar again."
                : "Google Calendar answered HTTP \(status)."
        }
    }

    /// Every event of the range, all pages.
    public static func events(from: UTCStamp, to: UTCStamp, accessToken: String,
                              fetch: @Sendable (URLRequest) async throws -> (Data, Int)) async throws -> [GoogleCalendar.Event] {
        var out: [GoogleCalendar.Event] = []
        var token: String?
        for _ in 0..<20 {
            let (data, status) = try await fetch(eventsRequest(from: from, to: to, pageToken: token, accessToken: accessToken))
            guard (200..<300).contains(status) else { throw Failure(status: status) }
            let page = try JSONDecoder().decode(Page.self, from: data)
            out += page.items ?? []
            token = page.nextPageToken
            if token == nil { break }
        }
        return out
    }

    /// Joins events and sessions. An event matches a session by calendar
    /// event id, else by meeting code, else by time: the session starts
    /// between 15 minutes before the event and its end. Each session joins
    /// at most one event. Sessions with no event become items of their own.
    /// All-day and cancelled events are left out. The result is in time order.
    public static func join(events: [GoogleCalendar.Event], sessions: [LibraryEntry],
                            provider: any MeetingProvider = GoogleMeetProvider()) -> [CalendarItem] {
        var items: [CalendarItem] = []
        var used = Set<String>()
        let timed = events.filter { $0.status != "cancelled" && $0.startStamp != nil }
        let sorted = sessions.sorted { $0.startedAt < $1.startedAt }

        // Pass 1: strong links (event id, meeting code). Pass 2: time.
        var links: [String: [String]] = [:]
        for e in timed {
            let code = e.linkTexts.lazy.compactMap { provider.meetingCode(inText: $0) }.first
            for s in sorted where !used.contains(s.id) {
                if s.calendarEventId == e.id || (code != nil && s.meetingCode == code && overlaps(s, e, slackMs: 6 * 3_600_000)) {
                    links[e.id, default: []].append(s.id)
                    used.insert(s.id)
                }
            }
        }
        for e in timed {
            for s in sorted where !used.contains(s.id) && s.calendarEventId == nil && overlaps(s, e, slackMs: earlySlackMs) {
                links[e.id, default: []].append(s.id)
                used.insert(s.id)
            }
        }

        for e in timed {
            let start = e.startStamp!
            let end = e.endStamp ?? start.advanced(byMilliseconds: 30 * 60_000)
            let mine = (e.attendees ?? []).first { $0.`self` == true }
            let people = (e.attendees ?? []).filter { $0.resource != true && $0.`self` != true }
                .map { LibraryPerson(name: $0.displayName, email: $0.email, organizer: $0.organizer == true) }
            let code = e.linkTexts.lazy.compactMap { provider.meetingCode(inText: $0) }.first
            let ids = (links[e.id] ?? []).reversed().map { $0 }
            items.append(CalendarItem(
                id: "event:" + e.id, title: e.summary?.isEmpty == false ? e.summary! : "Busy", start: start, end: end,
                eventId: e.id, joinURL: e.hangoutLink ?? code.map { GoogleMeetProvider.joinURL(code: $0) },
                meetingCode: code, people: people, sessionIds: ids, declined: mine?.responseStatus == "declined"))
        }
        for s in sorted where !used.contains(s.id) {
            let end = s.endedAt ?? s.startedAt.advanced(byMilliseconds: max(s.durationMs ?? 0, 15 * 60_000))
            items.append(CalendarItem(
                id: "session:" + s.id, title: s.displayTitle, start: s.startedAt, end: end, eventId: nil, joinURL: nil,
                meetingCode: s.meetingCode, people: s.people, sessionIds: [s.id], declined: false))
        }
        return items.sorted { $0.start != $1.start ? $0.start < $1.start : $0.id < $1.id }
    }

    private static func overlaps(_ s: LibraryEntry, _ e: GoogleCalendar.Event, slackMs: Int64) -> Bool {
        guard let start = e.startStamp else { return false }
        let end = e.endStamp ?? start.advanced(byMilliseconds: 30 * 60_000)
        return s.startedAt >= start.advanced(byMilliseconds: -slackMs) && s.startedAt < end
    }

    /// The local days of a week that contains `date`, from Monday or the
    /// first weekday of the calendar.
    public static func week(containing date: Date, calendar: Calendar = .current) -> [Date] {
        let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }
}
