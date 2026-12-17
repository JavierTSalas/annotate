import AnnotateCore
import Foundation

/// The Drive v3 calls that sync needs. All of them work with `drive.file`.
public struct DriveClient: Sendable {
    public static let apiBase = URL(string: "https://www.googleapis.com/drive/v3")!
    public static let uploadBase = URL(string: "https://www.googleapis.com/upload/drive/v3")!
    public static let folderMimeType = "application/vnd.google-apps.folder"

    public let auth: GoogleAuth
    public let http: HTTPClient

    public init(auth: GoogleAuth, http: HTTPClient? = nil) {
        self.auth = auth
        self.http = http ?? auth.http
    }

    public struct File: Decodable, Equatable, Sendable {
        public var id: String
        public var name: String?
        public var webViewLink: String?
        public var trashed: Bool?
        public var size: String?
    }

    public struct About: Decodable, Equatable, Sendable {
        public var emailAddress: String?
        public var displayName: String?
    }

    /// Sends a request with the access token. On 401 it refreshes the token once and tries again.
    func authorized(_ build: () -> URLRequest) async throws -> HTTPClient.Response {
        var request = build()
        request.setValue("Bearer \(try await auth.accessToken())", forHTTPHeaderField: "Authorization")
        let response = try await http.send(request)
        guard response.status == 401 else { return response }
        var retry = build()
        retry.setValue("Bearer \(try await auth.accessToken(forceRefresh: true))", forHTTPHeaderField: "Authorization")
        return try await http.send(retry)
    }

    static func url(_ base: URL, _ path: String, _ query: [String: String]) -> URL {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // `+` in a query value means a space to Google. Encode it.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    static func jsonRequest(_ url: URL, method: String, body: [String: Any]?) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        if let body {
            r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        return r
    }

    public func about() async throws -> About {
        let url = Self.url(Self.apiBase, "about", ["fields": "user(emailAddress,displayName)"])
        struct Wrapper: Decodable { var user: About }
        let response = try http.check(try await authorized { Self.jsonRequest(url, method: "GET", body: nil) })
        return try response.json(Wrapper.self).user
    }

    public func file(id: String) async throws -> File? {
        let url = Self.url(Self.apiBase, "files/\(id)", ["fields": "id,name,trashed,webViewLink,size"])
        let response = try await authorized { Self.jsonRequest(url, method: "GET", body: nil) }
        if response.status == 404 { return nil }
        return try http.check(response).json(File.self)
    }

    /// A folder with this name in `parent` that Annotate made earlier.
    public func findFolder(named name: String, in parent: String) async throws -> File? {
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let q = "name = '\(escaped)' and mimeType = '\(Self.folderMimeType)' and '\(parent)' in parents and trashed = false"
        let url = Self.url(Self.apiBase, "files", ["q": q, "fields": "files(id,name,webViewLink)", "spaces": "drive",
                                                   "pageSize": "10"])
        struct List: Decodable { var files: [File] }
        let response = try http.check(try await authorized { Self.jsonRequest(url, method: "GET", body: nil) })
        return try response.json(List.self).files.first
    }

    public func createFolder(named name: String, in parent: String) async throws -> File {
        let url = Self.url(Self.apiBase, "files", ["fields": "id,name,webViewLink"])
        let body: [String: Any] = ["name": name, "mimeType": Self.folderMimeType, "parents": [parent]]
        let response = try http.check(try await authorized { Self.jsonRequest(url, method: "POST", body: body) })
        return try response.json(File.self)
    }

    public func findOrCreateFolder(named name: String, in parent: String) async throws -> File {
        if let found = try await findFolder(named: name, in: parent) { return found }
        return try await createFolder(named: name, in: parent)
    }

    public enum ShareRole: String, Sendable, CaseIterable {
        case reader, commenter, writer
    }

    /// Shares a file or folder that Annotate made with one person.
    /// `drive.file` allows it for files that the app created.
    public func share(id: String, email: String, role: ShareRole, notify: Bool = true) async throws {
        let url = Self.url(Self.apiBase, "files/\(id)/permissions",
                           ["sendNotificationEmail": notify ? "true" : "false", "fields": "id"])
        let body: [String: Any] = ["type": "user", "role": role.rawValue, "emailAddress": email]
        try http.check(try await authorized { Self.jsonRequest(url, method: "POST", body: body) })
    }

    // MARK: Resumable upload

    /// Starts a resumable upload. Returns the session URL.
    ///
    /// - Parameter existingId: replaces the content of this file instead of creating a new one.
    public func startUpload(name: String, parent: String, contentType: String, size: Int64,
                            existingId: String? = nil) async throws -> URL {
        let url: URL, method: String, body: [String: Any]
        if let existingId {
            url = Self.url(Self.uploadBase, "files/\(existingId)", ["uploadType": "resumable", "fields": "id"])
            method = "PATCH"
            body = ["name": name]
        } else {
            url = Self.url(Self.uploadBase, "files", ["uploadType": "resumable", "fields": "id"])
            method = "POST"
            body = ["name": name, "parents": [parent]]
        }
        let response = try await authorized {
            var r = Self.jsonRequest(url, method: method, body: body)
            r.setValue(contentType, forHTTPHeaderField: "X-Upload-Content-Type")
            r.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
            return r
        }
        if response.status == 404, existingId != nil { throw UploadError.fileGone }
        try http.check(response)
        guard let location = response.header("Location"), let session = URL(string: location) else {
            throw DriveError(status: response.status, message: "No upload session URL", kind: .transient)
        }
        return session
    }

    public enum UploadError: Error, Equatable {
        /// The resumable session expired or was lost. Start a new one.
        case sessionGone
        /// The file to update no longer exists. Create a new one.
        case fileGone
    }

    public enum ChunkResult: Equatable, Sendable {
        /// The server has bytes `0..<confirmed`.
        case incomplete(confirmed: Int64)
        case complete(fileId: String)
    }

    /// Sends bytes `offset..<offset+data.count` of a file of `total` bytes.
    public func uploadChunk(session: URL, data: Data, offset: Int64, total: Int64) async throws -> ChunkResult {
        var r = URLRequest(url: session)
        r.httpMethod = "PUT"
        r.timeoutInterval = 120
        if data.isEmpty {
            r.setValue("bytes */\(total)", forHTTPHeaderField: "Content-Range")
        } else {
            r.setValue("bytes \(offset)-\(offset + Int64(data.count) - 1)/\(total)", forHTTPHeaderField: "Content-Range")
        }
        r.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        r.httpBody = data
        return try await chunkResult(try await http.send(r))
    }

    /// Asks how many bytes the server has.
    public func uploadStatus(session: URL, total: Int64) async throws -> ChunkResult {
        var r = URLRequest(url: session)
        r.httpMethod = "PUT"
        r.setValue("bytes */\(total)", forHTTPHeaderField: "Content-Range")
        r.setValue("0", forHTTPHeaderField: "Content-Length")
        return try await chunkResult(try await http.send(r))
    }

    func chunkResult(_ response: HTTPClient.Response) async throws -> ChunkResult {
        switch response.status {
        case 200, 201:
            struct Created: Decodable { var id: String }
            return .complete(fileId: try response.json(Created.self).id)
        case 308:
            // "Range: bytes=0-524287" means 524288 bytes arrived. No header means none.
            guard let range = response.header("Range"), let last = range.split(separator: "-").last,
                  let end = Int64(last) else { return .incomplete(confirmed: 0) }
            return .incomplete(confirmed: end + 1)
        case 404, 410:
            throw UploadError.sessionGone
        default:
            throw DriveError.from(status: response.status, body: response.body)
        }
    }

    public static func folderLink(id: String) -> String { "https://drive.google.com/drive/folders/\(id)" }
}
