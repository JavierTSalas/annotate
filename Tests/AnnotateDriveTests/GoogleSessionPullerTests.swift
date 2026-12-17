import CryptoKit
import Foundation
import XCTest
@testable import AnnotateCore
@testable import AnnotateDrive

/// A read-only Drive for pull tests: file lists with pages, shared folders,
/// and `alt=media` downloads with `Range`.
final class PullFake: @unchecked Sendable {
    struct Item {
        var id: String
        var name: String
        var parent: String
        var isFolder: Bool
        var data = Data()
        var shared = false
        var md5: String { Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    }

    private let lock = NSLock()
    private var items: [String: Item] = [:]
    private var nextId = 0
    /// The download of this file id at this offset fails once with `networkConnectionLost`.
    var failOnce: (id: String, offset: Int64)?
    /// List results per page. Small, so tests cover paging.
    let pageSize = 3

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    @discardableResult
    func add(_ name: String, parent: String, folder: Bool = false, data: Data = Data(), shared: Bool = false) -> String {
        locked {
            nextId += 1
            let id = "id\(nextId)"
            items[id] = Item(id: id, name: name, parent: parent, isFolder: folder, data: data, shared: shared)
            return id
        }
    }

    func update(_ id: String, data: Data) { locked { items[id]?.data = data } }

    func id(named name: String) -> String? { locked { items.values.first { $0.name == name }?.id } }

    /// Puts a local folder into the fake under `parent`. Returns the new folder id.
    @discardableResult
    func upload(folder: URL, parent: String) throws -> String {
        let id = add(folder.lastPathComponent, parent: parent, folder: true)
        let children = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                                   options: [.skipsHiddenFiles])
        for child in children {
            if (try child.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true {
                try upload(folder: child, parent: id)
            } else {
                add(child.lastPathComponent, parent: id, data: try Data(contentsOf: child))
            }
        }
        return id
    }

    private func json(_ item: Item) -> [String: Any] {
        var out: [String: Any] = ["id": item.id, "name": item.name,
                                  "modifiedTime": "2026-12-17T05:00:00.000Z",
                                  "webViewLink": "https://drive.google.com/file/d/\(item.id)/view"]
        if item.isFolder {
            out["mimeType"] = DriveClient.folderMimeType
        } else {
            out["mimeType"] = "application/octet-stream"
            out["size"] = String(item.data.count)
            out["md5Checksum"] = item.md5
        }
        if item.shared { out["owners"] = [["emailAddress": "owner@example.com", "displayName": "Owner"]] }
        return out
    }

    func handle(_ request: URLRequest, _ body: Data?) throws -> (Int, [String: String], Data) {
        let url = request.url!
        let q = Fixture.query(request)
        let path = url.path
        if path == "/drive/v3/files" {
            let query = q["q"] ?? ""
            let found: [Item] = locked {
                if query.contains("sharedWithMe = true") {
                    return items.values.filter { $0.shared && $0.isFolder && $0.name == "Annotate" }
                }
                let parent = query.components(separatedBy: "'")[1]
                return items.values.filter { $0.parent == parent }
            }
            let matches = found.sorted(by: { (a: Item, b: Item) -> Bool in a.id < b.id })
            let start = Int(q["pageToken"] ?? "0") ?? 0
            let page = Array(matches.dropFirst(start).prefix(pageSize))
            var out: [String: Any] = ["files": page.map(json)]
            if start + pageSize < matches.count { out["nextPageToken"] = String(start + pageSize) }
            return (200, ["Content-Type": "application/json"], Fixture.json(out))
        }
        if path.hasPrefix("/drive/v3/files/"), q["alt"] == "media" {
            let id = String(path.dropFirst("/drive/v3/files/".count))
            guard let item = locked({ items[id] }) else { return (404, [:], Data()) }
            var from: Int64 = 0, to = Int64(item.data.count) - 1
            if let range = request.value(forHTTPHeaderField: "Range") {
                let parts = range.replacingOccurrences(of: "bytes=", with: "").split(separator: "-")
                from = Int64(parts[0]) ?? 0
                if parts.count > 1, let end = Int64(parts[1]) { to = min(to, end) }
            }
            let shouldFail: Bool = locked {
                if let f = failOnce, f.id == id, f.offset == from {
                    failOnce = nil
                    return true
                }
                return false
            }
            if shouldFail { throw URLError(.networkConnectionLost) }
            guard from <= to else { return (416, [:], Data()) }
            let slice = item.data.subdata(in: Int(from)..<Int(to + 1))
            return (206, ["Content-Range": "bytes \(from)-\(to)/\(item.data.count)"], slice)
        }
        return (404, [:], Fixture.json(["error": ["message": "not found \(path)"]]))
    }
}

final class GoogleSessionPullerTests: XCTestCase {
    private var dir: URL!
    private var fake: PullFake!
    private var sessionFolder: URL!
    private var annotateId: String!

    override func setUpWithError() throws {
        dir = try Fixture.tempDir("pull")
        let fake = PullFake()
        self.fake = fake
        MockURLProtocol.reset { request, body in try fake.handle(request, body) }

        // The owner's session, with a 200 KB recording.
        let root = dir.appendingPathComponent("owner", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        sessionFolder = try SessionSimulator.run(root: root, startedAt: UTCStamp("2026-12-17T04:48:59.120Z")!,
                                                 title: "Weekly sync")
        let manifest = try SessionStore.load(folder: sessionFolder)
        var generator = SystemRandomNumberGenerator()
        try Data((0..<200_000).map { _ in UInt8.random(in: 0...255, using: &generator) })
            .write(to: sessionFolder.appendingPathComponent(manifest.recordings[0].file))

        annotateId = fake.add("Annotate", parent: "owner-root", folder: true, shared: true)
        try fake.upload(folder: sessionFolder, parent: annotateId)
        // A folder that is still uploading: no session.json.
        let partial = fake.add("2026-12-18T00-00-00Z uploading", parent: annotateId, folder: true)
        fake.add("notes.md", parent: partial, data: Data("# half".utf8))
        // A folder of the account itself with the same name, not shared: ignored.
        fake.add("Annotate", parent: "my-root", folder: true)
    }

    override func tearDownWithError() throws {
        MockURLProtocol.reset()
        try? FileManager.default.removeItem(at: dir)
    }

    private func puller(scope: String? = GoogleOAuth.requestedScopes, recordings: Bool = true) throws -> GoogleSessionPuller {
        let store = FileTokenStore(url: dir.appendingPathComponent("support/tokens.json"))
        try store.save(OAuthTokens(accessToken: "token-1", refreshToken: "r",
                                   expiresAt: Fixture.t0.advanced(byMilliseconds: 86_400_000), scope: scope))
        let auth = GoogleAuth(client: OAuthClient(id: "cid"), store: store,
                              http: HTTPClient(session: MockURLProtocol.session()), clock: { Fixture.t0 })
        return GoogleSessionPuller(client: DriveClient(auth: auth), destination: localRoot,
                                   includeRecordings: recordings, chunkSize: 64 * 1024, sleep: { _ in })
    }

    private var localRoot: URL { dir.appendingPathComponent("buddy", isDirectory: true) }
    private var localSession: URL { localRoot.appendingPathComponent(sessionFolder.lastPathComponent, isDirectory: true) }

    private func downloads() -> [URLRequest] {
        MockURLProtocol.requests.map(\.request).filter { Fixture.query($0)["alt"] == "media" }
    }

    func testFindsSharedFolders() async throws {
        let folders = try await puller().client.sharedAnnotateFolders()
        XCTAssertEqual(folders.map(\.id), [annotateId])
        XCTAssertEqual(folders.first?.owners?.first?.emailAddress, "owner@example.com")
    }

    func testPullsTheWholeSessionThenNothing() async throws {
        let p = try puller()
        let result = try await p.pull()
        XCTAssertEqual(result.copied, [sessionFolder.lastPathComponent])
        XCTAssertEqual(result.skipped, ["2026-12-18T00-00-00Z uploading"])

        for item in try SyncPlan.items(in: sessionFolder) {
            XCTAssertEqual(try Data(contentsOf: localSession.appendingPathComponent(item.path)),
                           try Data(contentsOf: sessionFolder.appendingPathComponent(item.path)), item.path)
        }
        let report = SessionVerifier.verify(folder: localSession)
        XCTAssertTrue(report.isValid, report.issues.map(\.description).joined(separator: "\n"))

        // Order: SESSION.md first, the recording last.
        let markdownId = fake.id(named: "SESSION.md")!
        XCTAssertTrue(downloads().first!.url!.path.hasSuffix("/\(markdownId)"))
        let recordingId = fake.id(named: try SessionStore.load(folder: sessionFolder).recordings[0].file)!
        XCTAssertTrue(downloads().last!.url!.path.hasSuffix("/\(recordingId)"))
        XCTAssertEqual(downloads().filter { $0.url!.path.hasSuffix("/\(recordingId)") }.count, 4, "200 KB in 64 KiB ranges")

        let server = fake!
        MockURLProtocol.reset { request, body in try server.handle(request, body) }
        let again = try await p.pull()
        XCTAssertEqual(again.unchanged, [sessionFolder.lastPathComponent])
        XCTAssertEqual(again.downloadedFiles, 0)
        XCTAssertTrue(downloads().isEmpty)
    }

    func testChangedFileDownloadsAgain() async throws {
        let p = try puller()
        _ = try await p.pull()
        // Same size, new content: only the checksum changes.
        let md = sessionFolder.appendingPathComponent("SESSION.md")
        var data = try Data(contentsOf: md)
        data[data.count - 1] = UInt8(ascii: "!")
        fake.update(fake.id(named: "SESSION.md")!, data: data)

        let server = fake!
        MockURLProtocol.reset { request, body in try server.handle(request, body) }
        let result = try await p.pull()
        XCTAssertEqual(result.updated, [sessionFolder.lastPathComponent])
        XCTAssertEqual(result.downloadedFiles, 1)
        XCTAssertEqual(try Data(contentsOf: localSession.appendingPathComponent("SESSION.md")), data)
    }

    func testRecordingsCanStayInDrive() async throws {
        let result = try await puller(recordings: false).pull()
        let file = try SessionStore.load(folder: sessionFolder).recordings[0].file
        XCTAssertEqual(result.streamOnly.map(\.path), [file])
        XCTAssertFalse(FileManager.default.fileExists(atPath: localSession.appendingPathComponent(file).path))
        let links = GoogleSessionPuller.streamLinks(session: localSession)
        XCTAssertEqual(links[file], "https://drive.google.com/file/d/\(fake.id(named: file)!)/view")
        XCTAssertTrue(FileManager.default.fileExists(atPath: localSession.appendingPathComponent("SESSION.md").path))
    }

    func testDownloadResumesAfterNetworkLoss() async throws {
        let file = try SessionStore.load(folder: sessionFolder).recordings[0].file
        let id = fake.id(named: file)!
        fake.failOnce = (id, 65_536)
        _ = try await puller().pull()
        let ranges = downloads().filter { $0.url!.path.hasSuffix("/\(id)") }.compactMap { $0.value(forHTTPHeaderField: "Range") }
        XCTAssertEqual(ranges.filter { $0.hasPrefix("bytes=0-") }.count, 1, "Confirmed bytes are not fetched again")
        XCTAssertEqual(ranges.filter { $0.hasPrefix("bytes=65536-") }.count, 2, "The lost range is asked again")
        XCTAssertEqual(try Data(contentsOf: localSession.appendingPathComponent(file)),
                       try Data(contentsOf: sessionFolder.appendingPathComponent(file)))
    }

    func testDownloadContinuesFromAPartialFile() async throws {
        let file = try SessionStore.load(folder: sessionFolder).recordings[0].file
        let id = fake.id(named: file)!
        let original = try Data(contentsOf: sessionFolder.appendingPathComponent(file))
        let target = localSession.appendingPathComponent(file)
        try FileManager.default.createDirectory(at: localSession, withIntermediateDirectories: true)
        // A quit left 100 000 bytes.
        try original.prefix(100_000).write(to: localSession.appendingPathComponent(".\(file).annotate-partial"))

        try await puller().client.download(fileId: id, size: Int64(original.count), to: target,
                                           chunkSize: 64 * 1024, sleep: { _ in })
        let ranges = downloads().compactMap { $0.value(forHTTPHeaderField: "Range") }
        XCTAssertEqual(ranges.first, "bytes=100000-165535")
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: localSession.appendingPathComponent(".\(file).annotate-partial").path))
    }

    func testMissingReadScopeAsksForANewSignIn() async throws {
        do {
            _ = try await puller(scope: GoogleOAuth.scope).pull()
            XCTFail("expected an error")
        } catch let error as DriveError {
            XCTAssertEqual(error.kind, .auth)
            XCTAssertTrue(error.message.contains("annotate sync login"))
        }
        XCTAssertTrue(downloads().isEmpty)
    }
}
