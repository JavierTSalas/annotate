import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import AnnotateCore

final class ReviewTests: XCTestCase {
    private var root: URL!
    private let start = UTCStamp("2026-12-17T04:48:59.120Z")!
    private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let example = repo.appendingPathComponent("Examples/2026-12-17T04-48-59Z weekly-sync")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-review-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func copyExample() throws -> URL {
        let dest = root.appendingPathComponent(Self.example.lastPathComponent)
        try FileManager.default.copyItem(at: Self.example, to: dest)
        return dest
    }

    // MARK: Data

    func testDataFromExample() throws {
        let d = try ReviewPage.data(folder: Self.example)
        XCTAssertEqual(d.session.title, "Weekly sync")
        XCTAssertEqual(d.video?.file, "recording_2026-12-17T04-49-00.120Z.mp4")
        XCTAssertEqual(d.video?.audioTrack, 1, "The page plays the mix")
        XCTAssertEqual(d.baseAt.rfc3339, "2026-12-17T04:49:00.120Z")
        XCTAssertEqual(d.durationMs, 90_000)
        XCTAssertEqual(d.moments.map(\.atMs), [6_600, 25_000], "Moment time is the video offset")
        XCTAssertEqual(d.moments.map(\.startMs), [4_400, 23_000])
        XCTAssertEqual(d.moments.map(\.index), [1, 2])
        XCTAssertEqual(d.moments[0].ink, "3 strokes in the top right (x 58-83%, y 22-40%)")
        XCTAssertEqual(d.moments[0].inkBox, [0.58, 0.22, 0.83, 0.4])
        XCTAssertEqual(d.moments[0].saidAround.map(\.atMs), [1_000, 3_800])
        XCTAssertEqual(d.segments.map(\.atMs), [1_000, 3_800, 14_000, 21_500], "Segment time equals offset_ms")
        XCTAssertTrue(d.hasTranscript)
        let me = try XCTUnwrap(d.talk.first { $0.speaker == .me })
        XCTAssertEqual(me.talkMs, 3_400 + 3_500)
        XCTAssertEqual(d.talk.map(\.share).reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertTrue(d.moments[0].markdown.contains("### Moment 1 · 00:00:06 · Weekly sync"))
        XCTAssertTrue(d.moments[0].markdown.contains("  - [00:00:01] others: Can you show where the forecast changed?"))
        XCTAssertTrue(d.moments[0].markdown.contains("- Screenshot: `moments/2026-12-17T04-49-06.720Z.png`"))
    }

    func testPlaysTheMixWithAMeetingTrack() throws {
        var m = try SessionStore.load(folder: Self.example)
        m.recordings[0].audioTracks = AudioTrack.standard + [AudioTrack(index: 4, source: .meeting)]
        XCTAssertEqual(ReviewData.build(manifest: m, transcript: []).video?.audioTrack, 1)
        m.recordings[0].audioTracks = [AudioTrack(index: 1, source: .microphone), AudioTrack(index: 2, source: .mix)]
        XCTAssertEqual(ReviewData.build(manifest: m, transcript: []).video?.audioTrack, 2, "Find the mix by source")
    }

    func testMeetingShowsInvitedPeople() throws {
        var m = try SessionStore.load(folder: Self.example)
        XCTAssertNil(ReviewData.build(manifest: m, transcript: []).meeting, "No meeting, no change")
        m.meeting = MeetingInfo(provider: .googleMeet, providerName: "Google Meet", title: "Weekly sync", code: "abc-defg-hij",
                                participants: [
                                    MeetingParticipant(name: "Priya Shah", email: "priya@example.com", source: .calendar, organizer: true, response: "accepted"),
                                    MeetingParticipant(email: "sam@example.com", source: .calendar),
                                    MeetingParticipant(name: "Me", source: .calendar, isSelf: true),
                                ])
        let meeting = try XCTUnwrap(ReviewData.build(manifest: m, transcript: []).meeting)
        XCTAssertEqual(meeting.providerName, "Google Meet")
        XCTAssertEqual(meeting.code, "abc-defg-hij")
        XCTAssertEqual(meeting.invited.map(\.label), ["Priya Shah", "sam@example.com"], "Self is left out; email when no name")
        XCTAssertEqual(meeting.invited.map(\.organizer), [true, false])

        let folder = try copyExample()
        try AnnotateJSON.encoder().encode(m).write(to: folder.appendingPathComponent(SessionStore.manifestName))
        let entry = try XCTUnwrap(ReviewLibrary.scan(root: root).sessions.first)
        XCTAssertEqual(entry.meeting, "Google Meet · Weekly sync")
        XCTAssertEqual(entry.invited, ["Priya Shah", "sam@example.com"])
    }

    func testNoRecordingAndNoTranscript() throws {
        let manifest = SessionManifest(
            id: "2026-12-17T04-48-59Z", startedAt: start, endedAt: start.advanced(byMilliseconds: 60_000),
            moments: [Moment(id: start.advanced(byMilliseconds: 12_000).fileName, startedAt: start.advanced(byMilliseconds: 10_000),
                             endedAt: start.advanced(byMilliseconds: 12_000), mode: .whiteboard, strokes: [])])
        let d = ReviewData.build(manifest: manifest, transcript: [])
        XCTAssertNil(d.video)
        XCTAssertFalse(d.hasTranscript)
        XCTAssertEqual(d.baseAt, start, "Without a recording, time 0 is the session start")
        XCTAssertEqual(d.durationMs, 60_000)
        XCTAssertEqual(d.moments.first?.atMs, 12_000)
        XCTAssertEqual(d.moments.first?.startMs, 10_000)
        XCTAssertNil(d.moments.first?.inkBox)
        XCTAssertEqual(d.talk.map(\.share), [0, 0])
        XCTAssertTrue(d.session.title.hasPrefix("Session "))
    }

    func testScriptIsSafeInsideAScriptElement() throws {
        var m = try SessionStore.load(folder: Self.example)
        m.title = "</script><script>alert(1)</script>\u{2028}"
        let json = try ReviewData.build(manifest: m, transcript: []).json()
        XCTAssertFalse(json.contains("<"))
        XCTAssertFalse(json.contains("\u{2028}"))
        let back = try AnnotateJSON.decoder().decode(ReviewData.self, from: Data(json.utf8))
        XCTAssertEqual(back.session.title, m.title)
    }

    // MARK: Files

    func testRenderWritesBothFiles() throws {
        let folder = try copyExample()
        let urls = try ReviewPage.render(folder: folder)
        XCTAssertEqual(urls.map(\.lastPathComponent), ["review.html", "review-data.js"])
        let html = try String(contentsOf: urls[0], encoding: .utf8)
        XCTAssertTrue(html.contains("<script src=\"review-data.js\"></script>"))
        let script = try String(contentsOf: urls[1], encoding: .utf8)
        XCTAssertTrue(script.contains("window.ANNOTATE_REVIEW = {"))
        // The data in the file decodes to the same value.
        let start = try XCTUnwrap(script.range(of: "= ")).upperBound
        let end = try XCTUnwrap(script.range(of: ";\n", options: .backwards)).lowerBound
        let decoded = try AnnotateJSON.decoder().decode(ReviewData.self, from: Data(script[start..<end].utf8))
        XCTAssertEqual(decoded, try ReviewPage.data(folder: folder))
        // Rendering keeps the session valid.
        XCTAssertEqual(SessionVerifier.verify(folder: folder).issues.filter { $0.severity == .error }, [])
    }

    func testPageNeedsNoNetwork() {
        for page in [ReviewAssets.reviewHTML, ReviewAssets.libraryHTML] {
            XCTAssertFalse(page.contains("http://"), "No absolute URL")
            XCTAssertFalse(page.contains("https://"), "No absolute URL")
            XCTAssertFalse(page.contains("fetch("))
            XCTAssertFalse(page.contains("XMLHttpRequest"))
            XCTAssertTrue(page.contains("connect-src 'none'"))
        }
    }

    func testEmbeddedPagesMatchViewerSources() throws {
        for (name, embedded) in [("review.html", ReviewAssets.reviewHTML), ("library.html", ReviewAssets.libraryHTML)] {
            let source = try String(contentsOf: Self.repo.appendingPathComponent("Viewer/\(name)"), encoding: .utf8)
            XCTAssertEqual(embedded + "\n", source, "Run Viewer/embed.sh after a change to Viewer/\(name)")
        }
    }

    // MARK: Library

    func testLibraryNewestFirstWithTranscripts() throws {
        _ = try copyExample()
        _ = try SessionSimulator.run(root: root, startedAt: start.advanced(byMilliseconds: 86_400_000), title: "Later")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("not a session"), withIntermediateDirectories: true)
        let lib = ReviewLibrary.scan(root: root)
        XCTAssertEqual(lib.sessions.map(\.title), ["Later", "Weekly sync"])
        XCTAssertEqual(lib.sessions[1].segments.count, 4)
        XCTAssertEqual(lib.sessions[1].moments, 2)
        let html = try lib.html()
        XCTAssertFalse(html.contains(ReviewLibrary.dataMarker))
        XCTAssertTrue(html.contains("Hosting costs doubled since October."))
    }

    // MARK: Server routes

    private func get(_ s: ReviewServer, _ target: String, _ headers: [String: String] = [:]) -> ReviewServer.Response {
        s.respond(.init(method: "GET", target: target, headers: headers))
    }

    private func body(_ r: ReviewServer.Response) -> String {
        if case .data(let d) = r.body { return String(decoding: d, as: UTF8.self) }
        return ""
    }

    func testServerRoutes() throws {
        let folder = try copyExample()
        // The example may ship rendered files. Remove them to prove the server writes nothing.
        for name in [ReviewPage.htmlName, ReviewPage.dataName] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        let s = ReviewServer(root: root)
        let path = ReviewServer.sessionPath(folder.lastPathComponent)
        XCTAssertEqual(path, "/s/2026-12-17T04-48-59Z%20weekly-sync/")

        XCTAssertTrue(body(get(s, "/")).contains("Weekly sync"))
        XCTAssertEqual(get(s, "/s/2026-12-17T04-48-59Z%20weekly-sync").status, 302)
        XCTAssertEqual(get(s, path).status, 200)
        XCTAssertTrue(body(get(s, path)).contains("review-data.js"))
        XCTAssertTrue(body(get(s, path + "review-data.js")).hasPrefix("// Annotate meeting review data"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("review-data.js").path),
                       "The server renders in memory and writes nothing")

        let png = get(s, path + "moments/2026-12-17T04-49-06.720Z.png")
        XCTAssertEqual(png.status, 200)
        XCTAssertEqual(png.header("Content-Type"), "image/png")
        XCTAssertEqual(png.header("Accept-Ranges"), "bytes")

        XCTAssertEqual(get(s, "/s/nope/").status, 404)
        XCTAssertEqual(get(s, path + "../../etc/passwd").status, 404)
        XCTAssertEqual(get(s, path + "%2E%2E/%2E%2E/etc/passwd").status, 404)
        XCTAssertEqual(get(s, "/s/..%2F..%2Fetc/passwd").status, 404)
        XCTAssertEqual(get(s, path + ".hidden").status, 404)
        XCTAssertEqual(s.respond(.init(method: "POST", target: "/")).status, 405)
    }

    func testServerRefusesOtherHosts() {
        let s = ReviewServer(root: root, port: 4747)
        XCTAssertEqual(get(s, "/", ["Host": "evil.example:4747"]).status, 403)
        XCTAssertEqual(get(s, "/", ["Host": "127.0.0.1:4747"]).status, 200)
        XCTAssertEqual(get(s, "/", ["host": "localhost:4747"]).status, 200)
    }

    func testByteRanges() throws {
        let folder = try copyExample()
        let file = folder.appendingPathComponent("video.mp4")
        try Data((0..<100).map { UInt8($0) }).write(to: file)
        let s = ReviewServer(root: root)
        let path = ReviewServer.sessionPath(folder.lastPathComponent) + "video.mp4"

        let r = get(s, path, ["Range": "bytes=10-19"])
        XCTAssertEqual(r.status, 206)
        XCTAssertEqual(r.header("Content-Range"), "bytes 10-19/100")
        XCTAssertEqual(r.body, .file(file.standardizedFileURL.resolvingSymlinksInPath(), offset: 10, length: 10))
        XCTAssertEqual(get(s, path, ["Range": "bytes=200-"]).status, 416)

        XCTAssertEqual(ReviewServer.parseRange("bytes=0-", size: 100).map { [$0.0, $0.1] }, [0, 99])
        XCTAssertEqual(ReviewServer.parseRange("bytes=-10", size: 100).map { [$0.0, $0.1] }, [90, 99])
        XCTAssertEqual(ReviewServer.parseRange("bytes=90-500", size: 100).map { [$0.0, $0.1] }, [90, 99])
        XCTAssertNil(ReviewServer.parseRange("bytes=5-1", size: 100))
        XCTAssertNil(ReviewServer.parseRange("items=0-1", size: 100))
    }

    func testHTTPServerOnLoopback() throws {
        let folder = try copyExample()
        try Data((0..<100).map { UInt8($0) }).write(to: folder.appendingPathComponent("video.mp4"))
        let server = try ReviewHTTPServer(root: root, port: 0)
        server.start()
        XCTAssertGreaterThan(server.port, 0)

        func fetch(_ path: String, range: String? = nil) throws -> (Int, Data) {
            var req = URLRequest(url: URL(string: server.baseURL + path)!)
            if let range { req.setValue(range, forHTTPHeaderField: "Range") }
            let done = expectation(description: path)
            let box = ResultBox()
            URLSession.shared.dataTask(with: req) { data, response, _ in
                box.value = ((response as? HTTPURLResponse)?.statusCode ?? 0, data ?? Data())
                done.fulfill()
            }.resume()
            wait(for: [done], timeout: 10)
            return box.value
        }

        let (status, page) = try fetch("/")
        XCTAssertEqual(status, 200)
        XCTAssertTrue(String(decoding: page, as: UTF8.self).contains("Weekly sync"))
        let session = ReviewServer.sessionPath(folder.lastPathComponent)
        let (s2, bytes) = try fetch(session + "video.mp4", range: "bytes=95-")
        XCTAssertEqual(s2, 206)
        XCTAssertEqual(Array(bytes), [95, 96, 97, 98, 99])
    }
}

private final class ResultBox: @unchecked Sendable {
    var value: (Int, Data) = (0, Data())
}
