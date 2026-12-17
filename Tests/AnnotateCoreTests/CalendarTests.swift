import XCTest
@testable import AnnotateCore

/// Workstream L, sessions app: the meetings calendar.
final class CalendarTests: XCTestCase {
    private let t0 = UTCStamp("2026-12-17T15:00:00.000Z")!

    private func entry(_ id: String, at minutes: Int64, code: String? = nil, event: String? = nil) -> LibraryEntry {
        LibraryEntry(id: id, folderPath: "/tmp/\(id)", title: id, meetingProvider: nil, meetingCode: code, calendarEventId: event,
                     startedAt: t0.advanced(byMilliseconds: minutes * 60_000), endedAt: nil, durationMs: 20 * 60_000,
                     moments: 0, hasRecording: true, hasTranscript: false, hasReviewPage: false, people: [], sync: .local)
    }

    private func events(_ json: String) throws -> [GoogleCalendar.Event] {
        try GoogleCalendar.parseEvents(Data(json.utf8))
    }

    private let sample = """
    {"items":[
     {"id":"e1","summary":"Weekly sync","start":{"dateTime":"2026-12-17T07:00:00-08:00"},"end":{"dateTime":"2026-12-17T07:30:00-08:00"},
      "hangoutLink":"https://meet.google.com/abc-defg-hij",
      "attendees":[{"email":"me@x.com","self":true,"responseStatus":"accepted"},{"email":"dana@x.com","displayName":"Dana","organizer":true},
                   {"email":"room@x.com","resource":true}]},
     {"id":"e2","summary":"Design crit","start":{"dateTime":"2026-12-17T17:00:00Z"},"end":{"dateTime":"2026-12-17T18:00:00Z"},
      "attendees":[{"email":"me@x.com","self":true,"responseStatus":"declined"}]},
     {"id":"e3","summary":"Holiday","start":{"date":"2026-12-17"},"end":{"date":"2026-12-18"}},
     {"id":"e4","status":"cancelled","summary":"Gone","start":{"dateTime":"2026-12-17T19:00:00Z"},"end":{"dateTime":"2026-12-17T19:30:00Z"}}
    ]}
    """

    func testJoinsByCodeTimeAndEventId() throws {
        let evs = try events(sample)
        let sessions = [
            entry("by-code", at: 2, code: "abc-defg-hij"),
            entry("by-time", at: 115),         // 16:55, five minutes before Design crit
            entry("stray", at: 300),
        ]
        let items = MeetingCalendar.join(events: evs, sessions: sessions)
        XCTAssertEqual(items.map(\.title), ["Weekly sync", "Design crit", "stray"])
        XCTAssertEqual(items[0].sessionIds, ["by-code"])
        XCTAssertEqual(items[0].people.map(\.label), ["Dana"])
        XCTAssertEqual(items[0].joinURL, "https://meet.google.com/abc-defg-hij")
        XCTAssertEqual(items[0].meetingCode, "abc-defg-hij")
        XCTAssertEqual(items[1].sessionIds, ["by-time"])
        XCTAssertTrue(items[1].declined)
        XCTAssertNil(items[2].eventId)
        XCTAssertTrue(items[2].isRecorded)

        let pinned = MeetingCalendar.join(events: evs, sessions: [entry("pinned", at: 300, event: "e2")])
        XCTAssertEqual(pinned.first { $0.eventId == "e2" }?.sessionIds, ["pinned"])
        XCTAssertEqual(pinned.count, 2)
    }

    func testTwoRecordingsOfOneMeeting() throws {
        let items = MeetingCalendar.join(events: try events(sample),
                                         sessions: [entry("a", at: 0), entry("b", at: 10)])
        XCTAssertEqual(items.first?.sessionIds, ["b", "a"])
    }

    func testPagesAndErrors() async throws {
        let page1 = #"{"items":[{"id":"p1","start":{"dateTime":"2026-12-17T15:00:00Z"}}],"nextPageToken":"N"}"#
        let page2 = #"{"items":[{"id":"p2","start":{"dateTime":"2026-12-17T16:00:00Z"}}]}"#
        let all = try await MeetingCalendar.events(from: t0, to: t0.advanced(byMilliseconds: 86_400_000), accessToken: "T") { r in
            XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer T")
            let hasToken = r.url!.query!.contains("pageToken=N")
            return (Data((hasToken ? page2 : page1).utf8), 200)
        }
        XCTAssertEqual(all.map(\.id), ["p1", "p2"])
        let item = MeetingCalendar.join(events: all, sessions: []).first
        XCTAssertEqual(item?.title, "Busy")

        do {
            _ = try await MeetingCalendar.events(from: t0, to: t0, accessToken: "T") { _ in (Data(), 403) }
            XCTFail("403 must throw")
        } catch let f as MeetingCalendar.Failure {
            XCTAssertEqual(f.status, 403)
            XCTAssertTrue(f.description.contains("Connect"))
        }
    }

    func testRequestRange() {
        let r = MeetingCalendar.eventsRequest(from: t0, to: t0.advanced(byMilliseconds: 7 * 86_400_000), accessToken: "x")
        let q = r.url!.query!
        XCTAssertTrue(q.contains("timeMin=2026-12-17T15:00:00.000Z"))
        XCTAssertTrue(q.contains("singleEvents=true"))
        XCTAssertFalse(q.contains("pageToken"))
    }

    func testWeek() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        cal.firstWeekday = 2
        let days = MeetingCalendar.week(containing: t0.date, calendar: cal)
        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(cal.component(.weekday, from: days[0]), 2)
        XCTAssertTrue(days[0] <= t0.date && t0.date < days[6].addingTimeInterval(86_400))
    }
}
