import XCTest
@testable import AnnotateCore

/// Workstream L, sessions app: the library and the review model.
final class LibraryTests: XCTestCase {
    private var root: URL!
    private let start = UTCStamp("2026-12-17T04:48:59.120Z")!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-library-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var example: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/2026-12-17T04-48-59Z weekly-sync", isDirectory: true)
    }

    private func copyExample(as name: String? = nil) throws -> URL {
        let dest = root.appendingPathComponent(name ?? example.lastPathComponent, isDirectory: true)
        try FileManager.default.copyItem(at: example, to: dest)
        return dest
    }

    /// Adds a `meeting` key the way the Google Meet workstream writes it.
    private func addMeeting(to folder: URL, title: String) throws {
        let url = folder.appendingPathComponent("session.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["meeting"] = [
            "provider": "google_meet", "provider_name": "Google Meet", "title": title, "code": "abc-defg-hij",
            "future_field": ["x": 1],
            "participants": [
                ["name": "Dana Ruiz", "email": "dana@example.com", "source": "calendar", "organizer": true],
                ["email": "lee@example.com", "source": "calendar"],
                ["name": "Me Myself", "email": "me@example.com", "source": "calendar", "is_self": true],
                ["name": "Dana Ruiz", "email": "dana@example.com", "source": "app"],
            ],
        ]
        try JSONSerialization.data(withJSONObject: json).write(to: url)
    }

    // MARK: Library

    func testListsNewestFirstAndSkipsOtherFolders() throws {
        _ = try copyExample()
        _ = try SessionSimulator.run(root: root, startedAt: start.advanced(byMilliseconds: 3_600_000), title: "Later")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("not a session"), withIntermediateDirectories: true)
        let entries = SessionLibrary(root: root, syncQueueURL: nil).refresh()
        XCTAssertEqual(entries.map(\.displayTitle), ["Later", "Weekly sync"])
        let weekly = try XCTUnwrap(entries.last)
        XCTAssertEqual(weekly.moments, 2)
        XCTAssertTrue(weekly.hasTranscript)
        XCTAssertTrue(weekly.hasRecording)
        XCTAssertEqual(weekly.durationMs, 90_000)
        XCTAssertEqual(weekly.sync, .local)
        XCTAssertTrue(weekly.people.isEmpty)
    }

    func testMeetingTitleAndPeople() throws {
        let folder = try copyExample()
        try addMeeting(to: folder, title: "Q4 forecast review")
        let e = try XCTUnwrap(SessionLibrary(root: root, syncQueueURL: nil).refresh().first)
        XCTAssertEqual(e.displayTitle, "Q4 forecast review")
        XCTAssertEqual(e.meetingProvider, "Google Meet")
        XCTAssertEqual(e.people.map(\.label), ["Dana Ruiz", "lee@example.com"])
        XCTAssertEqual(e.people.map(\.initials), ["DR", "L"])
        XCTAssertTrue(e.people[0].organizer)
    }

    func testUnknownMeetingFieldsDoNotHideTheSession() throws {
        let folder = try copyExample()
        let url = folder.appendingPathComponent("session.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["meeting"] = ["provider": "zoom_next", "attendance": ["x": 1], "title": ""]
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let e = try XCTUnwrap(SessionLibrary(root: root, syncQueueURL: nil).refresh().first)
        XCTAssertEqual(e.displayTitle, "Weekly sync")
    }

    func testSyncStateAndLink() throws {
        let folder = try copyExample()
        let queueURL = root.appendingPathComponent("support/sync-queue.json")
        let store = SyncQueueStore(url: queueURL)
        var job = SyncJob(sessionId: folder.lastPathComponent, folderPath: folder.path, destination: .google, now: start)
        job.state = .running
        job.remoteFolders[""] = "FOLDER123"
        try store.save(SyncQueue(jobs: [job]))
        let library = SessionLibrary(root: root, syncQueueURL: queueURL)
        var e = try XCTUnwrap(library.refresh().first)
        XCTAssertEqual(e.sync.state, .syncing)
        XCTAssertEqual(e.sync.link, "https://drive.google.com/drive/folders/FOLDER123")

        job.state = .done
        job.link = "file:///Drive/Annotate/x"
        job.destination = .driveFolder
        try store.save(SyncQueue(jobs: [job]))
        e = try XCTUnwrap(library.refresh().first)
        XCTAssertEqual(e.sync.state, .synced)
        XCTAssertEqual(e.sync.link, "file:///Drive/Annotate/x")

        job.state = .waitingForSignIn
        try store.save(SyncQueue(jobs: [job]))
        XCTAssertEqual(library.refresh().first?.sync.state, .waiting)
    }

    func testSearchTitlePeopleTranscriptAndInk() throws {
        let folder = try copyExample()
        try addMeeting(to: folder, title: "Q4 forecast review")
        _ = try SessionSimulator.run(root: root, startedAt: start.advanced(byMilliseconds: 3_600_000), title: "Other")
        let library = SessionLibrary(root: root, syncQueueURL: nil)
        library.refresh()

        XCTAssertEqual(library.search("").count, 2)
        XCTAssertEqual(library.search("q4 REVIEW").map(\.place), [.title])
        XCTAssertEqual(library.search("lee@").map(\.place), [.people])

        // Both sessions have the line. The simulated one is newer and first.
        let hosting = library.search("hosting doubled")
        XCTAssertEqual(hosting.map(\.entry.displayTitle), ["Other", "Q4 forecast review"])
        XCTAssertEqual(hosting.last?.place, .transcript)
        XCTAssertEqual(hosting.last?.offsetMs, 21_500)
        XCTAssertEqual(hosting.last?.snippet, "This row. Hosting costs doubled since October.")

        XCTAssertTrue(library.search("hosting zebra").isEmpty)
    }

    /// The search panel asks for the best few. They are the first few of all, and the count is of all.
    func testTheBestFewAreTheFirstOfAll() throws {
        for i in 0..<8 {
            _ = try SessionSimulator.run(root: root, startedAt: start.advanced(byMilliseconds: Int64(i) * 3_600_000), title: i % 2 == 0 ? "Weekly sync \(i)" : "Other \(i)")
        }
        let library = SessionLibrary(root: root, syncQueueURL: nil)
        library.refresh()
        let all = library.find("weekly sync")
        XCTAssertEqual(all.total, all.hits.count)
        XCTAssertGreaterThan(all.total, 2)
        let few = library.find("weekly sync", best: 2)
        XCTAssertEqual(few.total, all.total)
        let ranked = all.hits.sorted { $0.score != $1.score ? $0.score > $1.score : $0.entry.startedAt > $1.entry.startedAt }
        XCTAssertEqual(few.hits.map(\.entry.id), ranked.prefix(2).map(\.entry.id))
        XCTAssertEqual(library.find("weekly sync", best: 50).hits.count, all.total)
    }

    func testRefreshReadsChangedFilesOnly() throws {
        let folder = try copyExample()
        let library = SessionLibrary(root: root, syncQueueURL: nil)
        XCTAssertEqual(library.refresh().first?.hasTranscript, true)
        let transcript = folder.appendingPathComponent("transcript.json")
        try Data("[]".utf8).write(to: transcript)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: transcript.path)
        XCTAssertEqual(library.refresh().first?.hasTranscript, false)
        try FileManager.default.removeItem(at: folder)
        XCTAssertTrue(library.refresh().isEmpty)
    }

    func testSnippet() {
        let long = String(repeating: "a ", count: 100) + "needle" + String(repeating: " b", count: 100)
        let s = SessionLibrary.snippet(long, around: "needle", radius: 10)
        XCTAssertTrue(s.hasPrefix("…"))
        XCTAssertTrue(s.hasSuffix("…"))
        XCTAssertTrue(s.contains("needle"))
    }

    /// A hit of the search shows whole words around the match, never "…a O…".
    func testSnippetCutsBetweenWords() {
        let text = "We looked at the hosting costs for October and the Ops budget, then the plan for the next quarter of work."
        let s = SessionLibrary.snippet(text, around: "budget", radius: 20)
        XCTAssertTrue(s.contains("budget"))
        let inner = s.trimmingCharacters(in: CharacterSet(charactersIn: "…"))
        for word in inner.split(separator: " ") {
            XCTAssertTrue(text.split(separator: " ").contains(word), "“\(word)” is a cut word in “\(s)”")
        }
        // The match is near the start: a row of one line shows it.
        let at = s.distance(from: s.startIndex, to: s.range(of: "budget")!.lowerBound)
        XCTAssertLessThanOrEqual(at, 12)
        // Line breaks of the screen text become spaces.
        XCTAssertEqual(SessionLibrary.snippet("Ops\nbudget", around: "budget"), "Ops budget")
        // No match: the start of the text, cut between words.
        XCTAssertEqual(SessionLibrary.snippet("alpha beta gamma delta", around: "", radius: 4), "alpha…")
    }

    func testLibraryOfManySessionsIsFast() throws {
        for i in 0..<200 {
            _ = try SessionSimulator.run(root: root, startedAt: start.advanced(byMilliseconds: Int64(i) * 3_600_000),
                                         title: "Session \(i)")
        }
        let library = SessionLibrary(root: root, syncQueueURL: nil)
        library.refresh()
        let t0 = Date()
        library.refresh()
        let hits = library.search("forecast changed")
        let ms = Date().timeIntervalSince(t0) * 1000
        XCTAssertEqual(hits.count, 200)
        XCTAssertLessThan(ms, 300, "warm refresh and search of 200 sessions took \(ms) ms")
    }

    // MARK: Review

    func testReviewTimeline() throws {
        let review = try SessionReview(folder: try copyExample())
        XCTAssertEqual(review.recordingURL?.lastPathComponent, "recording_2026-12-17T04-49-00.120Z.mp4")
        XCTAssertEqual(review.durationMs, 90_000)
        XCTAssertEqual(review.markers.map(\.number), [1, 2])
        XCTAssertEqual(review.markers.map(\.positionMs), [6_600, 25_000])
        XCTAssertNotNil(review.markers[0].screenshot)
        XCTAssertEqual(review.markers[0].saidAround.count, 2)
        XCTAssertEqual(review.lanes[.me]?.count, 2)
        XCTAssertEqual(review.lanes[.others]?.count, 2)
        let share = review.talkShare
        XCTAssertEqual((share[.me] ?? 0) + (share[.others] ?? 0), 1, accuracy: 0.0001)
    }

    func testLineAtTimeAndSearch() throws {
        let review = try SessionReview(folder: try copyExample())
        XCTAssertNil(review.lineIndex(atMs: 500))
        XCTAssertEqual(review.lineIndex(atMs: 1_000), 0)
        XCTAssertEqual(review.lineIndex(atMs: 13_999), 1)
        XCTAssertEqual(review.lineIndex(atMs: 60_000), 3)
        XCTAssertEqual(review.lineIndex(atMs: 21_499), 2)
        XCTAssertEqual(review.search("hosting october"), [3])
        XCTAssertEqual(review.search("   "), [])
        XCTAssertEqual(review.marker(nearMs: 7_000, toleranceMs: 1_000)?.number, 1)
        XCTAssertNil(review.marker(nearMs: 15_000, toleranceMs: 1_000))
    }

    func testReviewWithoutRecordingOrTranscript() throws {
        let folder = try copyExample()
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
        where name.hasPrefix("recording_") || name.hasPrefix("transcript") {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        let review = try SessionReview(folder: folder)
        XCTAssertNil(review.recordingURL)
        XCTAssertTrue(review.transcript.isEmpty)
        XCTAssertTrue(review.talkShare.isEmpty)
        XCTAssertEqual(review.markers.count, 2)
        XCTAssertGreaterThan(review.durationMs, 0)
    }

    func testMarkdownForAgent() throws {
        let review = try SessionReview(folder: try copyExample())
        let one = review.markdown(for: review.markers[0])
        XCTAssertTrue(one.contains("moment 1 at 00:00:06"))
        XCTAssertTrue(one.contains("moments/2026-12-17T04-49-06.720Z.png"))
        XCTAssertTrue(one.contains("Me: Yes. This number"))
        let all = try review.agentMarkdown()
        XCTAssertTrue(all.contains("## Moment 2"))
        XCTAssertTrue(all.contains("## Transcript"))
    }

    func testTheDemoIsMarkedAndIsNoShortClip() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-demo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try DemoSession.add(root: root)
        let entry = try XCTUnwrap(SessionLibrary(root: root, syncQueueURL: nil).refresh().first { $0.folder.lastPathComponent == folder.lastPathComponent })
        XCTAssertEqual(entry.isDemo, true)
        XCTAssertFalse(entry.isShort(10 * 60_000))
    }

}
