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

    /// The answer of the person: `accepted`, `declined`, `tentative`, `needsAction`. Nil when they own it.
    public var answer: String?

    public var isRecorded: Bool { !sessionIds.isEmpty }
    /// A meeting with someone: guests or a call link. A flight or a reminder is not.
    public var isMeeting: Bool { !people.isEmpty || joinURL != nil }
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
                .map { LibraryPerson(name: $0.displayName, email: $0.email, organizer: $0.organizer == true, response: $0.responseStatus) }
            let code = e.linkTexts.lazy.compactMap { provider.meetingCode(inText: $0) }.first
            let ids = (links[e.id] ?? []).reversed().map { $0 }
            items.append(CalendarItem(
                id: "event:" + e.id, title: e.summary?.isEmpty == false ? e.summary! : "Busy", start: start, end: end,
                eventId: e.id, joinURL: e.hangoutLink ?? code.map { GoogleMeetProvider.joinURL(code: $0) },
                meetingCode: code, people: people, sessionIds: ids, declined: mine?.responseStatus == "declined",
                answer: mine?.responseStatus))
        }
        for s in sorted where !used.contains(s.id) {
            let end = s.endedAt ?? s.startedAt.advanced(byMilliseconds: max(s.durationMs ?? 0, 15 * 60_000))
            items.append(CalendarItem(
                id: "session:" + s.id, title: s.displayTitle, start: s.startedAt, end: end, eventId: nil, joinURL: nil,
                meetingCode: s.meetingCode, people: s.people, sessionIds: [s.id], declined: false))
        }
        return items.sorted { $0.start != $1.start ? $0.start < $1.start : $0.id < $1.id }
    }

    /// The meetings of the calendar for the library: what is coming up, soonest
    /// first, and what went by without a recording, newest first. Declined
    /// meetings, reminders and copies of the same event are left out.
    public static func agenda(events: [GoogleCalendar.Event], sessions: [LibraryEntry], now: UTCStamp,
                              aheadMs: Int64 = 14 * 86_400_000) -> (upcoming: [CalendarItem], missed: [CalendarItem]) {
        var seen = Set<String>()
        let items = join(events: events, sessions: sessions).filter {
            $0.eventId != nil && $0.isMeeting && !$0.declined
                && seen.insert("\($0.title.lowercased())|\($0.start.rfc3339)").inserted
        }
        let upcoming = items.filter { $0.end > now && $0.start < now.advanced(byMilliseconds: aheadMs) && !$0.isRecorded }
        return (upcoming, items.filter { $0.end <= now && !$0.isRecorded }.reversed())
    }

    /// The event of a recorded call that has no calendar facts yet. Only a sure
    /// match: the same meeting code near the time of the event, or a call with no code that ran
    /// during the one event with guests. A guess would put wrong names on a recording.
    public static func event(for s: LibraryEntry, in events: [GoogleCalendar.Event],
                             provider: any MeetingProvider = GoogleMeetProvider()) -> GoogleCalendar.Event? {
        guard s.meetingProvider != nil, s.calendarEventId == nil else { return nil }
        let live = events.filter { $0.status != "cancelled" && $0.startStamp != nil }
        if let code = s.meetingCode {
            return live.filter { e in
                e.linkTexts.contains { provider.meetingCode(inText: $0) == code } && overlaps(s, e, slackMs: 3 * 3_600_000)
            }.min { abs($0.startStamp!.milliseconds(since: s.startedAt)) < abs($1.startStamp!.milliseconds(since: s.startedAt)) }
        }
        let during = live.filter { e in
            overlaps(s, e, slackMs: earlySlackMs) && (e.attendees ?? []).contains { $0.`self` != true && $0.resource != true }
        }
        return during.count == 1 ? during[0] : nil
    }

    /// An invite as text to paste in a message: what, when, who, and the link.
    public static func inviteText(_ item: CalendarItem, timeZone: TimeZone = .current) -> String {
        let day = DateFormatter(), time = DateFormatter()
        for f in [day, time] { f.timeZone = timeZone }
        day.dateStyle = .full
        time.timeStyle = .short
        var lines = [item.title, "\(day.string(from: item.start.date)), \(time.string(from: item.start.date)) – \(time.string(from: item.end.date))"]
        if !item.people.isEmpty { lines.append("With " + item.people.map(\.shortLabel).joined(separator: ", ")) }
        if let url = item.joinURL { lines.append(url) }
        return lines.joined(separator: "\n")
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
