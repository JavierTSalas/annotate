#if os(macOS)
import Foundation
import XCTest
@testable import AnnotateCore
@testable import AnnotateDrive

final class SessionHandoffTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try Fixture.tempDir("handoff")
        MockURLProtocol.reset()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func client() throws -> DriveClient {
        let store = FileTokenStore(url: dir.appendingPathComponent("tokens.json"))
        try store.save(OAuthTokens(accessToken: "t", refreshToken: "r",
                                   expiresAt: Fixture.t0.advanced(byMilliseconds: 86_400_000)))
        let auth = GoogleAuth(client: OAuthClient(id: "cid"), store: store,
                              http: HTTPClient(session: MockURLProtocol.session()), clock: { Fixture.t0 })
        return DriveClient(auth: auth)
    }

    func testShareWithInviteesOncePerEmailWithoutNotification() async throws {
        MockURLProtocol.reset { request, body in
            let email = (try? JSONSerialization.jsonObject(with: body ?? Data())) as? [String: Any]
            if email?["emailAddress"] as? String == "bad@example.com" {
                return (400, [:], Fixture.json(["error": ["code": 400, "message": "Invalid email",
                                                          "errors": [["reason": "invalid"]]]]))
            }
            return (200, [:], Fixture.json(["id": "p1"]))
        }
        let failed = try await client().share(folderId: "F1",
                                              emails: ["a@example.com", "A@example.com ", "b@example.com",
                                                       "bad@example.com", ""])
        XCTAssertEqual(Array(failed.keys), ["bad@example.com"])
        let requests = MockURLProtocol.requests
        XCTAssertEqual(requests.count, 3)
        for logged in requests {
            XCTAssertEqual(logged.request.httpMethod, "POST")
            XCTAssertEqual(logged.request.url?.path, "/drive/v3/files/F1/permissions")
            XCTAssertEqual(Fixture.query(logged.request)["sendNotificationEmail"], "false")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: logged.body ?? Data()) as? [String: Any])
            XCTAssertEqual(body["role"] as? String, "reader")
            XCTAssertEqual(body["type"] as? String, "user")
        }
    }

    func testShareStopsOnSignInError() async throws {
        MockURLProtocol.reset { request, _ in
            if request.url?.host == "oauth2.googleapis.com" {
                return (400, [:], Fixture.json(["error": "invalid_grant"]))
            }
            return (401, [:], Fixture.json(["error": ["code": 401, "message": "Invalid Credentials"]]))
        }
        do {
            try await client().share(folderId: "F1", emails: ["a@example.com", "b@example.com"])
            XCTFail("expected an error")
        } catch let error as DriveError {
            XCTAssertEqual(error.kind, .auth)
        }
    }

    func testSessionFolderLinkBeforeUpload() async throws {
        MockURLProtocol.reset { request, _ in
            if request.httpMethod == "GET", request.url?.path == "/drive/v3/files/ROOT" {
                return (200, [:], Fixture.json(["id": "ROOT", "name": "Annotate", "trashed": false]))
            }
            if request.httpMethod == "GET" { return (200, [:], Fixture.json(["files": []])) }
            return (200, [:], Fixture.json(["id": "S1", "name": "2026-12-17T050000Z",
                                            "webViewLink": "https://drive.google.com/drive/folders/S1"]))
        }
        let link = try await client().sessionFolder(sessionId: "2026-12-17T050000Z", root: .inMemory("ROOT"))
        XCTAssertEqual(link, SessionFolderLink(folderId: "S1", link: "https://drive.google.com/drive/folders/S1"))
        let create = try XCTUnwrap(MockURLProtocol.requests.last)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: create.body ?? Data()) as? [String: Any])
        XCTAssertEqual(body["parents"] as? [String], ["ROOT"])
    }

    func testJobFolderLink() {
        var job = SyncJob(sessionId: "s", folderPath: "/tmp/s", destination: .google, now: Fixture.t0)
        XCTAssertNil(job.driveFolderLink)
        job.remoteFolders[""] = "S1"
        XCTAssertEqual(job.driveFolderLink, "https://drive.google.com/drive/folders/S1")
    }
}
#endif
