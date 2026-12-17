import AnnotateCore
import Foundation

/// A Drive file with the fields that pull needs.
public struct DriveItem: Decodable, Equatable, Sendable {
    public struct Owner: Decodable, Equatable, Sendable {
        public var emailAddress: String?
        public var displayName: String?
    }

    public var id: String
    public var name: String
    public var mimeType: String?
    /// Bytes, as Drive sends them: a string. Absent for folders and Google Docs.
    public var size: String?
    public var modifiedTime: String?
    public var md5Checksum: String?
    public var webViewLink: String?
    public var owners: [Owner]?

    public var isFolder: Bool { mimeType == DriveClient.folderMimeType }
    public var byteCount: Int64 { size.flatMap(Int64.init) ?? 0 }
}

/// Read calls. They need `drive.readonly` for files that another person made.
extension DriveClient {
    static let itemFields = "id,name,mimeType,size,modifiedTime,md5Checksum,webViewLink,owners(emailAddress,displayName)"

    struct ItemList: Decodable {
        var nextPageToken: String?
        var files: [DriveItem]
    }

    func list(query q: String) async throws -> [DriveItem] {
        var out: [DriveItem] = []
        var pageToken: String?
        repeat {
            var params = ["q": q, "fields": "nextPageToken,files(\(Self.itemFields))", "pageSize": "1000",
                          "supportsAllDrives": "true", "includeItemsFromAllDrives": "true", "spaces": "drive"]
            if let pageToken { params["pageToken"] = pageToken }
            let url = Self.url(Self.apiBase, "files", params)
            let response = try http.check(try await authorized { Self.jsonRequest(url, method: "GET", body: nil) })
            let page = try response.json(ItemList.self)
            out += page.files
            pageToken = page.nextPageToken
        } while pageToken != nil
        return out
    }

    /// The files and folders directly inside a folder.
    public func children(of folderId: String) async throws -> [DriveItem] {
        try await list(query: "'\(folderId)' in parents and trashed = false")
    }

    /// `Annotate` folders that other people shared with this account.
    public func sharedAnnotateFolders() async throws -> [DriveItem] {
        try await list(query: "name = '\(AnnotateDrive.rootFolderName)' and mimeType = '\(Self.folderMimeType)' "
                       + "and sharedWithMe = true and trashed = false")
    }

    /// Downloads a file to `destination`.
    ///
    /// Bytes go to a hidden `.<name>.annotate-partial` file next to it, in
    /// ranges of `chunkSize`. A new call continues from the size of that
    /// file, so a network loss or a quit does not start over. The finished
    /// file replaces `destination`.
    public func download(fileId: String, size: Int64, to destination: URL, chunkSize: Int64 = 8 * 1024 * 1024,
                         maxAttempts: Int = 6,
                         progress: @Sendable (Int64) -> Void = { _ in },
                         sleep: @Sendable (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0 * 1_000_000) })
        async throws {
        let fm = FileManager.default
        let dir = destination.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let partial = dir.appendingPathComponent(".\(destination.lastPathComponent).annotate-partial")
        if !fm.fileExists(atPath: partial.path) { _ = fm.createFile(atPath: partial.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: partial)
        defer { try? handle.close() }
        var offset = Int64(try handle.seekToEnd())
        if offset > size {
            try handle.truncate(atOffset: 0)
            offset = 0
        }
        let url = Self.url(Self.apiBase, "files/\(fileId)", ["alt": "media", "supportsAllDrives": "true"])
        var attempts = 0
        while offset < size {
            try Task.checkCancellation()
            let end = min(size, offset + chunkSize) - 1
            let from = offset
            do {
                let response = try await authorized {
                    var r = URLRequest(url: url)
                    r.httpMethod = "GET"
                    r.timeoutInterval = 120
                    r.setValue("bytes=\(from)-\(end)", forHTTPHeaderField: "Range")
                    return r
                }
                switch response.status {
                case 206:
                    break
                case 200:
                    // The server sent the whole file. Start the partial again.
                    try handle.truncate(atOffset: 0)
                    offset = 0
                case 416:
                    // The partial already has every byte.
                    offset = size
                    continue
                default:
                    throw DriveError.from(status: response.status, body: response.body)
                }
                guard !response.body.isEmpty else {
                    throw DriveError(status: response.status, message: "Empty download range", kind: .transient)
                }
                try handle.seek(toOffset: UInt64(offset))
                try handle.write(contentsOf: response.body)
                offset += Int64(response.body.count)
                progress(offset)
                attempts = 0
            } catch {
                let driveError = DriveError.from(error)
                guard driveError.kind == .transient || driveError.kind == .offline else { throw driveError }
                attempts += 1
                if attempts >= maxAttempts { throw driveError }
                await sleep(UInt64(1_000) << UInt64(min(attempts - 1, 5)))
            }
        }
        try handle.synchronize()
        try handle.close()
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: partial)
        } else {
            try fm.moveItem(at: partial, to: destination)
        }
    }
}

extension DriveClient {
    /// One file with its size and MD5, or nil when Drive does not have it (or it is in the trash).
    public func item(id: String) async throws -> DriveItem? {
        let url = Self.url(Self.apiBase, "files/\(id)", ["fields": Self.itemFields + ",trashed", "supportsAllDrives": "true"])
        let response = try await authorized { Self.jsonRequest(url, method: "GET", body: nil) }
        if response.status == 404 { return nil }
        struct Trashed: Decodable { var trashed: Bool? }
        let checked = try http.check(response)
        if (try? checked.json(Trashed.self))?.trashed == true { return nil }
        return try checked.json(DriveItem.self)
    }
}

extension DriveClient {
    /// The bytes `range` of a file. The player asks for the parts it needs.
    public func read(fileId: String, range: Range<Int64>) async throws -> Data {
        let url = Self.url(Self.apiBase, "files/\(fileId)", ["alt": "media", "supportsAllDrives": "true"])
        let response = try await authorized {
            var r = URLRequest(url: url)
            r.httpMethod = "GET"
            r.timeoutInterval = 30
            r.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
            return r
        }
        guard response.status == 206 || (response.status == 200 && range.lowerBound == 0) else {
            throw DriveError.from(status: response.status, body: response.body)
        }
        return response.body.prefix(Int(range.upperBound - range.lowerBound))
    }
}
