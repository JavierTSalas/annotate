import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AnnotateCore

final class GoogleMeetProviderTests: XCTestCase {
    let meet = GoogleMeetProvider()
    let chrome = "com.google.Chrome"

    func testMeetingCode() {
        XCTAssertTrue(GoogleMeetProvider.isMeetingCode("abc-defg-hij"))
        XCTAssertFalse(GoogleMeetProvider.isMeetingCode("abc-defg-hi"))
        XCTAssertFalse(GoogleMeetProvider.isMeetingCode("ABC-DEFG-HIJ"))
        XCTAssertFalse(GoogleMeetProvider.isMeetingCode("landing"))
    }

    func testChromeWindowTitles() {
        let cases: [(String, String?, String?, Bool)] = [
            ("Meet - abc-defg-hij - Google Chrome", "abc-defg-hij", nil, false),
            ("Meet – abc-defg-hij - Google Chrome - Javier (Work)", "abc-defg-hij", nil, false),
            ("Meet - abc-defg-hij - Camera or microphone recording - Google Chrome", "abc-defg-hij", nil, true),
            ("Meet - Weekly sync - Google Chrome", nil, "Weekly sync", false),
            ("Meet - abc-defg-hij and 3 more pages - Personal - Microsoft\u{200B} Edge", "abc-defg-hij", nil, false),
            ("Meet - abc-defg-hij — Mozilla Firefox", "abc-defg-hij", nil, false),
            ("Meet - abc-defg-hij", "abc-defg-hij", nil, false),
            ("abc-defg-hij", "abc-defg-hij", nil, false),
        ]
        for (title, code, name, capturing) in cases {
            let m = meet.match(MeetingSignal(appBundleID: chrome, title: title))
            XCTAssertNotNil(m, title)
            XCTAssertEqual(m?.meeting.code, code, title)
            XCTAssertEqual(m?.meeting.title, name, title)
            XCTAssertEqual(m?.capturingMedia, capturing, title)
            XCTAssertEqual(m?.meeting.provider, .googleMeet)
        }
    }

    func testNotAMeeting() {
        for title in ["Google Meet", "Google Meet - Google Chrome", "Inbox - Gmail - Google Chrome",
                      "Meet - Google Chrome", "Meeting notes - Google Docs"] {
            XCTAssertNil(meet.match(MeetingSignal(appBundleID: chrome, title: title)), title)
        }
        // A Meet-like title in an app that cannot show Meet.
        XCTAssertNil(meet.match(MeetingSignal(appBundleID: "com.apple.Notes", title: "Meet - abc-defg-hij")))
    }

    func testURLs() {
        let m = meet.match(MeetingSignal(kind: .tab, appBundleID: "com.apple.Safari", title: "Meet",
                                         url: "https://meet.google.com/abc-defg-hij?authuser=1"))
        XCTAssertEqual(m?.meeting.code, "abc-defg-hij")
        XCTAssertEqual(m?.meeting.url, "https://meet.google.com/abc-defg-hij")
        XCTAssertNotNil(meet.match(MeetingSignal(kind: .tab, appBundleID: chrome,
                                                 url: "https://meet.google.com/lookup/xyz123")))
        XCTAssertNil(meet.match(MeetingSignal(kind: .tab, appBundleID: chrome, title: "Meet - abc-defg-hij",
                                              url: "https://meet.google.com/landing")))
        XCTAssertNil(meet.match(MeetingSignal(kind: .tab, appBundleID: chrome, title: "Meet - abc-defg-hij",
                                              url: "https://example.com/abc-defg-hij")))
    }

    func testWebAppShim() {
        let m = meet.match(MeetingSignal(appBundleID: "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
                                         title: "Meet - abc-defg-hij"))
        XCTAssertEqual(m?.meeting.code, "abc-defg-hij")
        XCTAssertEqual(BrowserCatalog.audioProcessPrefixes(for: m!.meeting.app!), ["com.google.Chrome"])
    }

    func testCodeInText() {
        XCTAssertEqual(meet.meetingCode(inText: "Join: https://meet.google.com/abc-defg-hij?pli=1"), "abc-defg-hij")
        XCTAssertEqual(meet.meetingCode(inText: "meet.google.com/landing then meet.google.com/xyz-abcd-efg"), "xyz-abcd-efg")
        XCTAssertNil(meet.meetingCode(inText: "https://zoom.us/j/123"))
    }

    func testBrowserAudioProcesses() {
        XCTAssertTrue(BrowserCatalog.anyProcess(["com.google.Chrome.helper"], carriesAudioOf: "com.google.Chrome"))
        XCTAssertTrue(BrowserCatalog.anyProcess(["com.apple.WebKit.GPU"], carriesAudioOf: "com.apple.Safari"))
        XCTAssertFalse(BrowserCatalog.anyProcess(["com.google.Chrome.canary.helper"], carriesAudioOf: "com.google.Chrome"))
        XCTAssertFalse(BrowserCatalog.anyProcess(["us.zoom.xos"], carriesAudioOf: "com.google.Chrome"))
    }
}

final class MeetingDetectorTests: XCTestCase {
    let anchor = ClockAnchor(utc: UTCStamp("2026-12-17T10:00:00.000Z")!, monotonicMs: 0)
    let chrome = "com.google.Chrome"

    func meetWindow(_ title: String = "Meet - abc-defg-hij - Google Chrome") -> MeetingSignal {
        MeetingSignal(appBundleID: chrome, appName: "Google Chrome", title: title)
    }

    func run(_ detector: inout MeetingDetector, _ snaps: [MeetingSnapshot]) -> [MeetingEvent] {
        snaps.flatMap { detector.observe($0) }
    }

    func testLobbyWithoutMicrophoneIsNotACall() {
        var d = MeetingDetector(anchor: anchor)
        let events = run(&d, (0..<10).map { MeetingSnapshot(atMs: Int64($0) * 2000, signals: [meetWindow()],
                                                             microphoneUsers: []) })
        XCTAssertTrue(events.isEmpty)
    }

    func testCallStartsAfterStableTimeAndEndsAfterGrace() {
        var d = MeetingDetector(anchor: anchor)
        let mic = ["com.google.Chrome.helper"]
        var events = run(&d, [
            MeetingSnapshot(atMs: 0, signals: [meetWindow()], microphoneUsers: mic),
            MeetingSnapshot(atMs: 2000, signals: [meetWindow()], microphoneUsers: mic),
        ])
        XCTAssertTrue(events.isEmpty)
        events = d.observe(MeetingSnapshot(atMs: 4000, signals: [meetWindow()], microphoneUsers: mic))
        XCTAssertEqual(events.map(\.kind), [.started])
        XCTAssertEqual(events.first?.meeting.code, "abc-defg-hij")
        XCTAssertEqual(events.first?.meeting.startedAt, UTCStamp("2026-12-17T10:00:00.000Z"))

        // The person switches to a slides tab: the window title changes,
        // the browser still records. The call stays.
        events = run(&d, (3..<20).map { MeetingSnapshot(atMs: Int64($0) * 2000,
                                                        signals: [meetWindow("Q4 plan - Google Slides - Google Chrome")],
                                                        microphoneUsers: mic) })
        XCTAssertTrue(events.isEmpty)
        XCTAssertNotNil(d.current)

        // The tab closes and the microphone stops: ended after 15 s.
        events = run(&d, (20..<27).map { MeetingSnapshot(atMs: Int64($0) * 2000, signals: [], microphoneUsers: []) })
        XCTAssertTrue(events.isEmpty)
        events = d.observe(MeetingSnapshot(atMs: 54_000, signals: [], microphoneUsers: []))
        XCTAssertEqual(events.map(\.kind), [.ended])
        XCTAssertEqual(events.first?.meeting.endedAt, UTCStamp("2026-12-17T10:00:38.000Z"))
        XCTAssertNil(d.current)
    }

    func testMediaNoteStartsWithoutMicrophoneInfo() {
        var d = MeetingDetector(config: .init(startWithoutMicrophoneInfo: false), anchor: anchor)
        let title = "Meet - abc-defg-hij - Microphone recording - Google Chrome"
        let events = run(&d, [0, 2000, 4000].map { MeetingSnapshot(atMs: $0, signals: [meetWindow(title)]) })
        XCTAssertEqual(events.map(\.kind), [.started])
    }

    func testTitleArrivesLaterAsUpdate() {
        var d = MeetingDetector(config: .init(startStableMs: 0), anchor: anchor)
        _ = d.observe(MeetingSnapshot(atMs: 0, signals: [meetWindow()], microphoneUsers: [chrome]))
        let tab = MeetingSignal(kind: .tab, appBundleID: chrome, title: "Meet - Weekly sync",
                                url: "https://meet.google.com/abc-defg-hij")
        let events = d.observe(MeetingSnapshot(atMs: 2000, signals: [tab], microphoneUsers: [chrome]))
        XCTAssertEqual(events.map(\.kind), [.updated])
        XCTAssertEqual(events.first?.meeting.title, "Weekly sync")
        XCTAssertEqual(events.first?.meeting.code, "abc-defg-hij")
    }

    func testSwitchingCallsEndsTheFirst() {
        var d = MeetingDetector(config: .init(startStableMs: 0, endGraceMs: 0), anchor: anchor)
        _ = d.observe(MeetingSnapshot(atMs: 0, signals: [meetWindow()], microphoneUsers: nil))
        let events = d.observe(MeetingSnapshot(atMs: 2000, signals: [meetWindow("Meet - xyz-abcd-efg")],
                                               microphoneUsers: nil))
        XCTAssertEqual(events.map(\.kind), [.ended, .started])
        XCTAssertEqual(events.last?.meeting.code, "xyz-abcd-efg")
    }

    func testMonitorStreamsEvents() async {
        let snaps = [0, 2000, 4000].map {
            MeetingSnapshot(atMs: Int64($0), signals: [meetWindow()], microphoneUsers: [chrome])
        }
        let monitor = MeetingMonitor(source: ScriptedMeetingSignalSource(snaps), intervalMs: 1)
        var kinds: [MeetingEvent.Kind] = []
        for await event in monitor.events(anchor: anchor) {
            kinds.append(event.kind)
            break
        }
        XCTAssertEqual(kinds, [.started])
    }
}

final class MeetingAdvisorTests: XCTestCase {
    let m = MeetingInfo(provider: .googleMeet, providerName: "Google Meet", code: "abc-defg-hij")

    func event(_ kind: MeetingEvent.Kind) -> MeetingEvent { MeetingEvent(kind: kind, meeting: m, atMs: 0) }

    func testPolicies() {
        XCTAssertEqual(MeetingAdvisor.actions(for: event(.started), policy: .off, isRecording: false,
                                              startedForThisMeeting: false), [])
        XCTAssertEqual(MeetingAdvisor.actions(for: event(.started), policy: .offer, isRecording: false,
                                              startedForThisMeeting: false), [.lookUpCalendar(m), .offerRecording(m)])
        XCTAssertEqual(MeetingAdvisor.actions(for: event(.started), policy: .auto, isRecording: false,
                                              startedForThisMeeting: false), [.lookUpCalendar(m), .startRecording(m)])
        XCTAssertEqual(MeetingAdvisor.actions(for: event(.started), policy: .offer, isRecording: true,
                                              startedForThisMeeting: false), [.lookUpCalendar(m), .attach(m)])
    }

    func testEndNeverStopsAManualRecording() {
        XCTAssertEqual(MeetingAdvisor.actions(for: event(.ended), policy: .auto, isRecording: true,
                                              startedForThisMeeting: false), [.attach(m)])
        XCTAssertEqual(MeetingAdvisor.actions(for: event(.ended), policy: .auto, isRecording: true,
                                              startedForThisMeeting: true), [.attach(m), .stopRecording(m)])
        XCTAssertEqual(MeetingAdvisor.actions(for: event(.ended), policy: .offer, isRecording: true,
                                              startedForThisMeeting: true), [.attach(m), .offerStop(m)])
        XCTAssertEqual(MeetingAdvisor.actions(for: event(.ended), policy: .offer, isRecording: false,
                                              startedForThisMeeting: false), [])
    }

    func testSessionTitle() {
        XCTAssertEqual(MeetingAdvisor.sessionTitle(for: m), "Google Meet abc-defg-hij")
        var t = m; t.title = "Weekly sync"
        XCTAssertEqual(MeetingAdvisor.sessionTitle(for: t), "Weekly sync")
    }
}

final class GoogleCalendarTests: XCTestCase {
    static let eventsJSON = """
    {"items": [
      {"id": "cancelled1", "status": "cancelled", "summary": "Old", "hangoutLink": "https://meet.google.com/abc-defg-hij",
       "start": {"dateTime": "2026-12-17T02:00:00-08:00"}},
      {"id": "evt1", "status": "confirmed", "summary": "Weekly sync",
       "hangoutLink": "https://meet.google.com/abc-defg-hij",
       "start": {"dateTime": "2026-12-17T02:00:00-08:00"}, "end": {"dateTime": "2026-12-17T02:30:00-08:00"},
       "attendees": [
         {"email": "ana@example.com", "displayName": "Ana", "organizer": true, "responseStatus": "accepted"},
         {"email": "me@example.com", "self": true, "responseStatus": "accepted"},
         {"email": "room@resource.calendar.google.com", "displayName": "Room 4", "resource": true}
       ]},
      {"id": "evt2", "summary": "Lunch", "start": {"date": "2026-12-17"}},
      {"id": "evt3", "summary": "Design review", "location": "meet.google.com/xyz-abcd-efg",
       "start": {"dateTime": "2026-12-17T11:00:00Z"}}
    ]}
    """

    let at = UTCStamp("2026-12-17T10:05:00.000Z")!

    func testParseTime() {
        XCTAssertEqual(GoogleCalendar.parseTime("2026-12-17T02:00:00-08:00"), UTCStamp("2026-12-17T10:00:00.000Z"))
        XCTAssertEqual(GoogleCalendar.parseTime("2026-12-17T15:30:00.5+05:30"), UTCStamp("2026-12-17T10:00:00.500Z"))
        XCTAssertEqual(GoogleCalendar.parseTime("2026-12-17T10:00:00Z"), UTCStamp("2026-12-17T10:00:00.000Z"))
        XCTAssertNil(GoogleCalendar.parseTime("2026-12-17"))
    }

    func testMatchByCodeAndEnrich() throws {
        let events = try GoogleCalendar.parseEvents(Data(Self.eventsJSON.utf8))
        let meeting = MeetingInfo(provider: .googleMeet, providerName: "Google Meet", code: "abc-defg-hij")
        let event = try XCTUnwrap(GoogleCalendar.bestEvent(for: meeting, in: events, at: at, provider: GoogleMeetProvider()))
        XCTAssertEqual(event.id, "evt1")
        let enriched = GoogleCalendar.enrich(meeting, with: event)
        XCTAssertEqual(enriched.title, "Weekly sync")
        XCTAssertEqual(enriched.scheduledStart, UTCStamp("2026-12-17T10:00:00.000Z"))
        XCTAssertEqual(enriched.participants.map(\.label), ["Ana", "me@example.com"])
        XCTAssertEqual(enriched.participants.first?.organizer, true)
        XCTAssertEqual(enriched.participants.last?.isSelf, true)
    }

    func testMatchByLocationAndByTitle() throws {
        let events = try GoogleCalendar.parseEvents(Data(Self.eventsJSON.utf8))
        let byLocation = MeetingInfo(provider: .googleMeet, providerName: "Google Meet", code: "xyz-abcd-efg")
        XCTAssertEqual(GoogleCalendar.bestEvent(for: byLocation, in: events, at: at, provider: GoogleMeetProvider())?.id, "evt3")
        let byTitle = MeetingInfo(provider: .googleMeet, providerName: "Google Meet", title: "design review")
        XCTAssertEqual(GoogleCalendar.bestEvent(for: byTitle, in: events, at: at, provider: GoogleMeetProvider())?.id, "evt3")
        let none = MeetingInfo(provider: .googleMeet, providerName: "Google Meet", code: "qqq-qqqq-qqq")
        XCTAssertNil(GoogleCalendar.bestEvent(for: none, in: events, at: at, provider: GoogleMeetProvider()))
    }

    func testRequest() {
        let r = GoogleCalendar.eventsRequest(around: at, accessToken: "tok")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        let url = r.url!.absoluteString
        XCTAssertTrue(url.hasPrefix("https://www.googleapis.com/calendar/v3/calendars/primary/events?"))
        XCTAssertTrue(url.contains("singleEvents=true"))
        XCTAssertTrue(url.contains("timeMin=2026-12-17T07:05:00.000Z"))
    }

    func testEnricherThroughFakeHTTP() async throws {
        let body = Data(Self.eventsJSON.utf8)
        let enricher = GoogleCalendarEnricher(accessToken: { "tok" }, fetch: { _ in (body, 200) })
        let meeting = MeetingInfo(provider: .googleMeet, providerName: "Google Meet", code: "abc-defg-hij")
        let out = try await enricher.enrich(meeting, at: at)
        XCTAssertEqual(out.title, "Weekly sync")
        let refused = GoogleCalendarEnricher(accessToken: { "tok" }, fetch: { _ in (Data(), 403) })
        do {
            _ = try await refused.enrich(meeting, at: at)
            XCTFail("expected an error")
        } catch let e as GoogleCalendarEnricher.Failure {
            XCTAssertEqual(e, .http(403))
        }
    }
}

final class MeetingSessionTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-meet-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testMeetingIsStoredRebuiltAndRendered() throws {
        let anchor = ClockAnchor(utc: UTCStamp("2026-12-17T10:00:00.000Z")!, monotonicMs: 1_000)
        var meeting = MeetingInfo(provider: .googleMeet, providerName: "Google Meet", title: "Weekly sync",
                                  code: "abc-defg-hij", app: "com.google.Chrome")
        let store = try SessionStore(root: root, anchor: anchor, title: MeetingAdvisor.sessionTitle(for: meeting))
        try store.setMeeting(meeting, atMonotonicMs: 2_000)
        meeting.participants = [MeetingParticipant(name: "Ana", email: "ana@example.com", source: .calendar, organizer: true)]
        try store.setMeeting(meeting, atMonotonicMs: 3_000)
        try store.finish(atMonotonicMs: 10_000)

        XCTAssertEqual(try SessionStore.load(folder: store.folder).meeting, meeting)
        let md = try String(contentsOf: store.folder.appendingPathComponent("SESSION.md"), encoding: .utf8)
        XCTAssertTrue(md.contains("- Meeting: Google Meet, \"Weekly sync\", code `abc-defg-hij`"), md)
        XCTAssertTrue(md.contains("- Invitees: Ana (organizer)"), md)

        try FileManager.default.removeItem(at: store.folder.appendingPathComponent("session.json"))
        XCTAssertEqual(try SessionStore.rebuild(folder: store.folder).meeting, meeting)
        XCTAssertTrue(SessionVerifier.verify(folder: store.folder).isValid)

        var later = meeting
        later.endedAt = UTCStamp("2026-12-17T10:00:09.000Z")
        XCTAssertEqual(try SessionStore.attachMeeting(later, folder: store.folder).meeting, later)
        XCTAssertEqual(try SessionStore.rebuild(folder: store.folder).meeting, later)
    }

    func testOldManifestWithoutMeetingDecodes() throws {
        let json = #"{"provider":"google_meet"}"#
        let m = try AnnotateJSON.decoder().decode(MeetingInfo.self, from: Data(json.utf8))
        XCTAssertEqual(m.providerName, "google_meet")
        XCTAssertEqual(m.participants, [])
    }

    func testSettingsDefaults() throws {
        let s = try AnnotateJSON.decoder().decode(AnnotateSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(s.meetingRecording, .offer)
        XCTAssertTrue(s.meetingCalendarLookup)
        let bad = try AnnotateJSON.decoder().decode(AnnotateSettings.self,
                                                   from: Data(#"{"meeting_recording":"sometimes"}"#.utf8))
        XCTAssertEqual(bad.meetingRecording, .offer)
    }
}

final class MeetingJSONTests: XCTestCase {
    func testSnapshotRoundTripsAsSnakeCase() throws {
        let snap = MeetingSnapshot(atMs: 5, signals: [MeetingSignal(appBundleID: "com.google.Chrome",
                                                                    title: "Meet - abc-defg-hij", windowID: 42)],
                                   microphoneUsers: ["com.google.Chrome.helper"])
        let data = try AnnotateJSON.encoder().encode(snap)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"app_bundle_id\""), text)
        XCTAssertTrue(text.contains("\"window_id\""), text)
        XCTAssertEqual(try AnnotateJSON.decoder().decode(MeetingSnapshot.self, from: data), snap)
        let event = MeetingEvent(kind: .started, meeting: MeetingInfo(provider: .googleMeet, providerName: "Google Meet"),
                                 atMs: 1, windowID: 7)
        let eventData = try AnnotateJSON.encoder().encode(event)
        XCTAssertEqual(try AnnotateJSON.decoder().decode(MeetingEvent.self, from: eventData), event)
    }
}

final class MeetingHandoffTests: XCTestCase {
    let meeting = MeetingInfo(provider: .googleMeet, providerName: "Google Meet", calendarEventId: "evt1", participants: [
        MeetingParticipant(name: "Ana", email: "ana@acme.com", source: .calendar, organizer: true),
        MeetingParticipant(email: "me@acme.com", source: .calendar, isSelf: true),
        MeetingParticipant(email: "Bo@ACME.com", source: .calendar),
        MeetingParticipant(email: "bo@acme.com", source: .calendar),
        MeetingParticipant(email: "guest@partner.io", source: .calendar),
        MeetingParticipant(email: "room@acme.com.resource.calendar.google.com", source: .calendar),
        MeetingParticipant(name: "No mail", source: .calendar),
    ])

    func testShareTargets() {
        XCTAssertEqual(MeetingHandoff.shareTargets(for: meeting, policy: .sameDomain, ownerEmail: "me@acme.com"),
                       ["ana@acme.com", "bo@acme.com"])
        XCTAssertEqual(MeetingHandoff.shareTargets(for: meeting, policy: .allInvitees, ownerEmail: "me@acme.com"),
                       ["ana@acme.com", "bo@acme.com", "guest@partner.io"])
        XCTAssertEqual(MeetingHandoff.shareTargets(for: meeting, policy: .nobody, ownerEmail: "me@acme.com"), [])
        // A public mail domain is no company: same_domain shares with nobody.
        var gmail = meeting
        gmail.participants = [MeetingParticipant(email: "x@gmail.com", source: .calendar)]
        XCTAssertEqual(MeetingHandoff.shareTargets(for: gmail, policy: .sameDomain, ownerEmail: "me@gmail.com"), [])
        XCTAssertEqual(MeetingHandoff.shareTargets(for: meeting, policy: .sameDomain, ownerEmail: nil), [])
    }

    func testDescriptionBlockIsReplacedNotRepeated() {
        let folder = URL(string: "https://drive.google.com/drive/folders/F1")!
        let block = MeetingHandoff.calendarBlock(folder: folder)
        XCTAssertTrue(block.contains("This meeting was recorded with Annotate."))
        XCTAssertTrue(block.contains("https://drive.google.com/drive/folders/F1"))
        XCTAssertEqual(MeetingHandoff.description(nil, with: block), block)
        let once = MeetingHandoff.description("Agenda: Q4", with: block)
        XCTAssertTrue(once.hasPrefix("Agenda: Q4\n\n"))
        let block2 = MeetingHandoff.calendarBlock(folder: URL(string: "https://drive.google.com/drive/folders/F2")!)
        let twice = MeetingHandoff.description(once, with: block2)
        XCTAssertEqual(twice.components(separatedBy: MeetingHandoff.beginMarker).count, 2)
        XCTAssertTrue(twice.contains("F2"))
        XCTAssertFalse(twice.contains("F1"))
        XCTAssertTrue(twice.hasPrefix("Agenda: Q4"))
    }

    func testPublisherPatchesOnceAndSendsNoEmail() async throws {
        final class Log: @unchecked Sendable { var requests: [URLRequest] = [] }
        let log = Log()
        let event = #"{"id":"evt1","description":"Agenda"}"#
        let publisher = GoogleCalendarLinkPublisher(accessToken: { "tok" }, fetch: { r in
            log.requests.append(r)
            return (Data(event.utf8), 200)
        })
        let ok = try await publisher.publish(meeting: meeting, folder: URL(string: "https://drive.google.com/x")!)
        XCTAssertTrue(ok)
        XCTAssertEqual(log.requests.map { $0.httpMethod ?? "" }, ["GET", "PATCH"])
        let patch = log.requests[1]
        XCTAssertTrue(patch.url!.absoluteString.hasSuffix("/events/evt1?sendUpdates=none"))
        let body = try JSONSerialization.jsonObject(with: patch.httpBody!) as! [String: String]
        XCTAssertTrue(body["description"]!.hasPrefix("Agenda\n\n" + MeetingHandoff.beginMarker))

        var noEvent = meeting
        noEvent.calendarEventId = nil
        let none = try await publisher.publish(meeting: noEvent, folder: URL(string: "https://drive.google.com/x")!)
        XCTAssertFalse(none)
    }

    func testSettingsKeys() throws {
        var s = AnnotateSettings()
        XCTAssertEqual(s.meetingShareWith, .allInvitees)
        try s.set(.meetingShareWith, to: "same_domain")
        XCTAssertEqual(s.value(for: .meetingShareWith), "same_domain")
        try s.set(.meetingRecording, to: "auto")
        XCTAssertEqual(s.meetingRecording, .auto)
        XCTAssertThrowsError(try s.set(.meetingRecording, to: "sometimes"))
    }
}

final class StopReasonTests: XCTestCase {
    func testStopReasonReachesTheEvents() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-reason-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let anchor = ClockAnchor(utc: UTCStamp("2026-12-17T10:00:00.000Z")!, monotonicMs: 0)
        let store = try SessionStore(root: root, anchor: anchor, title: "Weekly sync")
        let video = try store.recordingStarted(atMonotonicMs: 100)
        try Data().write(to: video)
        store.stopReason = "meeting_offer"
        try store.finish(atMonotonicMs: 5_000)
        let events = try SessionStore.readEvents(folder: store.folder)
        XCTAssertEqual(events.first { $0.type == .recordingStopped }?.reason, "meeting_offer")
        XCTAssertEqual(events.first { $0.type == .sessionEnded }?.reason, "meeting_offer")
        XCTAssertNil(events.first { $0.type == .sessionStarted }?.reason)
    }
}
