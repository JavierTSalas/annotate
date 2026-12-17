import Foundation
@testable import AnnotateCore
@testable import AnnotateDrive

/// A small in-memory Google Drive behind `MockURLProtocol`.
///
/// It implements what sync uses: folder search and create, file get, about,
/// resumable upload start (POST for new files, PATCH for updates), chunk PUTs
/// with `Content-Range`, and status queries.
final class FakeDrive: @unchecked Sendable {
    struct Item {
        var id: String
        var name: String
        var parent: String
        var isFolder: Bool
        var data = Data()
        var gone = false
    }

    struct Upload {
        var fileId: String?
        var name: String
        var parent: String
        var total: Int64
        var received = Data()
        var done: String?
    }

    private let lock = NSLock()
    private var items: [String: Item] = [:]
    private var uploads: [String: Upload] = [:]
    private var nextId = 0
    private var _completed: [String] = []
    private var _events: [String] = []

    /// The access token that the server accepts.
    var token = "token-1"
    /// The size of the recording. Failures below apply only to uploads of this size.
    var recordingSize: Int64 = -1
    /// The chunk PUT at this offset fails once with `networkConnectionLost`.
    var failOnceAtOffset: Int64?
    /// Every PUT of the recording after its first chunk fails with `notConnectedToInternet`.
    var networkDown = false

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    func set(_ change: (FakeDrive) -> Void) { locked { change(self) } }

    /// Names of finished uploads, in order.
    var completed: [String] { locked { _completed } }
    /// A log: `start NAME`, `patch ID`, `chunk SESSION FROM-TO`, `status SESSION`, `fail SESSION FROM`.
    var events: [String] { locked { _events } }

    func item(_ id: String) -> Item? { locked { items[id] } }

    func data(ofFileNamed name: String) -> Data? {
        locked { items.values.first { !$0.isFolder && !$0.gone && $0.name == name }?.data }
    }

    func parent(ofFileNamed name: String) -> String? {
        locked { items.values.first { !$0.isFolder && !$0.gone && $0.name == name }?.parent }
    }

    /// Folder names from the root down to the folder, for example `["Annotate", "<id>", "moments"]`.
    func path(ofFolder id: String) -> [String] {
        locked {
            var out: [String] = []
            var current = id
            while let item = items[current] {
                out.insert(item.name, at: 0)
                current = item.parent
            }
            return out
        }
    }

    func remove(_ id: String) { locked { items[id]?.gone = true } }

    private func newId(_ prefix: String) -> String {
        nextId += 1
        return "\(prefix)\(nextId)"
    }

    private func ok(_ object: Any) -> (Int, [String: String], Data) {
        (200, ["Content-Type": "application/json"], Fixture.json(object))
    }

    private func notFound() -> (Int, [String: String], Data) {
        (404, [:], Fixture.json(["error": ["code": 404, "message": "File not found",
                                           "errors": [["reason": "notFound"]]]]))
    }

    private func incomplete(_ received: Int) -> (Int, [String: String], Data) {
        (308, received > 0 ? ["Range": "bytes=0-\(received - 1)"] : [:], Data())
    }

    func handle(_ request: URLRequest, _ body: Data?) throws -> (Int, [String: String], Data) {
        try locked { try route(request, body ?? Data()) }
    }

    private func route(_ request: URLRequest, _ body: Data) throws -> (Int, [String: String], Data) {
        let url = request.url!
        let method = request.httpMethod ?? "GET"
        if url.host == "upload.test" { return try put(url.absoluteString, request, body) }

        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)" else {
            return (401, [:], Fixture.json(["error": ["code": 401, "message": "Invalid Credentials"]]))
        }
        let path = url.path
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]

        switch (method, path) {
        case ("GET", "/drive/v3/about"):
            return ok(["user": ["emailAddress": "me@example.com", "displayName": "Me"]])

        case ("GET", "/drive/v3/files"):
            let q = Fixture.query(request)["q"] ?? ""
            let name = between(q, "name = '", "' and mimeType")
            let parent = between(q, "and '", "' in parents")
            let found = items.values.filter { $0.isFolder && !$0.gone && $0.name == name && $0.parent == parent }
                .sorted { $0.id < $1.id }
            return ok(["files": found.map { ["id": $0.id, "name": $0.name] }])

        case ("POST", "/drive/v3/files"):
            let id = newId("folder")
            let parent = (json["parents"] as? [String])?.first ?? "root"
            items[id] = Item(id: id, name: json["name"] as? String ?? "", parent: parent, isFolder: true)
            return ok(["id": id, "name": items[id]!.name, "webViewLink": DriveClient.folderLink(id: id)])

        case ("POST", "/upload/drive/v3/files"):
            let name = json["name"] as? String ?? ""
            let total = Int64(request.value(forHTTPHeaderField: "X-Upload-Content-Length") ?? "") ?? -1
            let session = "https://upload.test/session/\(newId("s"))"
            uploads[session] = Upload(fileId: nil, name: name, parent: (json["parents"] as? [String])?.first ?? "root",
                                      total: total)
            _events.append("start \(name)")
            return (200, ["Location": session], Data())

        default:
            break
        }

        let parts = path.split(separator: "/").map(String.init)
        if method == "GET", parts.count == 4, parts[2] == "files" {
            guard let item = items[parts[3]], !item.gone else { return notFound() }
            return ok(["id": item.id, "name": item.name, "trashed": false])
        }
        if method == "PATCH", parts.count == 5, parts[0] == "upload", parts[3] == "files" {
            let id = parts[4]
            guard let item = items[id], !item.gone else { return notFound() }
            let total = Int64(request.value(forHTTPHeaderField: "X-Upload-Content-Length") ?? "") ?? -1
            let session = "https://upload.test/session/\(newId("s"))"
            uploads[session] = Upload(fileId: id, name: json["name"] as? String ?? item.name, parent: item.parent,
                                      total: total)
            _events.append("patch \(id)")
            return (200, ["Location": session], Data())
        }
        return notFound()
    }

    private func put(_ session: String, _ request: URLRequest, _ body: Data) throws -> (Int, [String: String], Data) {
        guard var upload = uploads[session] else { return notFound() }
        let short = session.replacingOccurrences(of: "https://upload.test/session/", with: "")
        let range = request.value(forHTTPHeaderField: "Content-Range") ?? ""
        let isRecording = upload.total == recordingSize

        // "bytes */TOTAL": a status query.
        if range.hasPrefix("bytes */") {
            if isRecording && networkDown {
                _events.append("fail \(short) status")
                throw URLError(.notConnectedToInternet)
            }
            _events.append("status \(short)")
            if upload.total == 0 && upload.done == nil { return finish(session, &upload) }
            if let done = upload.done { return ok(["id": done]) }
            return incomplete(upload.received.count)
        }

        // "bytes FROM-TO/TOTAL"
        let spec = range.replacingOccurrences(of: "bytes ", with: "")
        let fromTo = spec.split(separator: "/").first?.split(separator: "-").compactMap { Int64($0) } ?? []
        guard fromTo.count == 2 else { return (400, [:], Data()) }
        let from = fromTo[0], to = fromTo[1]
        if isRecording && failOnceAtOffset == from {
            failOnceAtOffset = nil
            _events.append("fail \(short) \(from)")
            throw URLError(.networkConnectionLost)
        }
        if isRecording && networkDown && from > 0 {
            _events.append("fail \(short) \(from)")
            throw URLError(.notConnectedToInternet)
        }
        guard from == Int64(upload.received.count), to - from + 1 == Int64(body.count) else {
            return incomplete(upload.received.count)
        }
        _events.append("chunk \(short) \(from)-\(to)")
        upload.received.append(body)
        if Int64(upload.received.count) == upload.total { return finish(session, &upload) }
        uploads[session] = upload
        return incomplete(upload.received.count)
    }

    private func finish(_ session: String, _ upload: inout Upload) -> (Int, [String: String], Data) {
        let id: String
        if let existing = upload.fileId, items[existing] != nil {
            id = existing
            items[id]?.data = upload.received
            items[id]?.name = upload.name
        } else {
            id = newId("file")
            items[id] = Item(id: id, name: upload.name, parent: upload.parent, isFolder: false, data: upload.received)
        }
        upload.done = id
        uploads[session] = upload
        _completed.append(upload.name)
        return (200, ["Content-Type": "application/json"], Fixture.json(["id": id]))
    }

    private func between(_ text: String, _ a: String, _ b: String) -> String {
        guard let start = text.range(of: a) else { return "" }
        let rest = text[start.upperBound...]
        guard let end = rest.range(of: b) else { return "" }
        return String(rest[..<end.lowerBound])
    }
}
