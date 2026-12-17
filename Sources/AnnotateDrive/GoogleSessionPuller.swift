import AnnotateCore
import Foundation

/// Downloads sessions that a teammate shared, through the Drive API.
///
/// The teammate runs `annotate sync share EMAIL`. This account then sees
/// their `Annotate` folder under "Shared with me". `pull` copies each session
/// in it into the local sessions folder: text first, screenshots second,
/// recordings last. It needs no Google Drive for desktop.
///
/// A hidden `.annotate-pull.json` in each local session remembers the Drive
/// version of each file, so the next pull downloads only what changed.
/// With `includeRecordings` off, recordings stay in Drive and
/// `.annotate-remote.json` keeps a link that streams them in the browser.
public struct GoogleSessionPuller: Sendable {
    public static let indexName = ".annotate-pull.json"
    public static let remoteName = ".annotate-remote.json"

    public struct StreamLink: Equatable, Sendable, Encodable {
        public var session: String
        public var path: String
        public var link: String
    }

    public struct Result: Equatable, Sendable, Encodable {
        public var copied: [String] = []
        public var updated: [String] = []
        public var unchanged: [String] = []
        /// Folders without `session.json`: not sessions, or still uploading.
        public var skipped: [String] = []
        /// Recordings that stay in Drive. Open them with `annotate sync open`.
        public var streamOnly: [StreamLink] = []
        public var downloadedFiles = 0
    }

    struct IndexEntry: Codable, Equatable {
        var id: String
        var md5: String?
        var modifiedTime: String?
        var size: Int64

        init(_ item: DriveItem) {
            id = item.id
            md5 = item.md5Checksum
            modifiedTime = item.modifiedTime
            size = item.byteCount
        }

        func matches(_ item: DriveItem) -> Bool {
            guard id == item.id, size == item.byteCount else { return false }
            if let md5, let other = item.md5Checksum { return md5 == other }
            return modifiedTime == item.modifiedTime
        }
    }

    public let client: DriveClient
    public let destination: URL
    public let includeRecordings: Bool
    public let chunkSize: Int64
    public let sleep: @Sendable (UInt64) async -> Void

    public init(client: DriveClient, destination: URL, includeRecordings: Bool = true,
                chunkSize: Int64 = 8 * 1024 * 1024,
                sleep: @escaping @Sendable (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0 * 1_000_000) }) {
        self.client = client
        self.destination = destination
        self.includeRecordings = includeRecordings
        self.chunkSize = chunkSize
        self.sleep = sleep
    }

    /// Pulls every session in the given folders, or in every `Annotate` folder shared with this account.
    public func pull(folderIds: [String]? = nil, progress: @Sendable (String) -> Void = { _ in }) async throws -> Result {
        if let tokens = try await client.auth.tokens(), tokens.scope != nil, !tokens.canReadShared {
            throw DriveError(message: "Sign in again to allow Annotate to read shared sessions: annotate sync login",
                             kind: .auth)
        }
        let sources: [String]
        if let folderIds {
            sources = folderIds
        } else {
            sources = try await client.sharedAnnotateFolders().map(\.id)
        }
        var result = Result()
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for source in sources {
            let children = try await client.children(of: source).filter { $0.isFolder && !$0.name.hasPrefix(".") }
            for folder in children.sorted(by: { $0.name < $1.name }) {
                try Task.checkCancellation()
                try await pullSession(folder, into: &result, progress: progress)
            }
        }
        return result
    }

    /// Every file under a folder, with its path inside it.
    func walk(_ folderId: String, prefix: String = "") async throws -> [(path: String, item: DriveItem)] {
        var out: [(path: String, item: DriveItem)] = []
        for item in try await client.children(of: folderId) where !item.name.hasPrefix(".") {
            let path = prefix.isEmpty ? item.name : "\(prefix)/\(item.name)"
            if item.isFolder {
                out += try await walk(item.id, prefix: path)
            } else {
                out.append((path, item))
            }
        }
        return out
    }

    /// Download order: text with `SESSION.md` first, screenshots, recordings.
    static func order(_ a: String, _ b: String) -> Bool {
        let ta = SyncPlan.tier(forPath: a), tb = SyncPlan.tier(forPath: b)
        if ta != tb { return ta < tb }
        let fa = a == SessionStore.markdownName, fb = b == SessionStore.markdownName
        if fa != fb { return fa }
        return a < b
    }

    func pullSession(_ folder: DriveItem, into result: inout Result, progress: @Sendable (String) -> Void) async throws {
        let name = folder.name
        let files = try await walk(folder.id).sorted { Self.order($0.path, $1.path) }
        guard files.contains(where: { $0.path == SessionStore.manifestName }) else {
            result.skipped.append(name)
            return
        }
        let fm = FileManager.default
        let local = destination.appendingPathComponent(name, isDirectory: true)
        let existed = fm.fileExists(atPath: local.appendingPathComponent(SessionStore.manifestName).path)
        try fm.createDirectory(at: local, withIntermediateDirectories: true)

        let indexURL = local.appendingPathComponent(Self.indexName)
        var index = (try? JSONDecoder().decode([String: IndexEntry].self, from: Data(contentsOf: indexURL))) ?? [:]
        let remoteURL = local.appendingPathComponent(Self.remoteName)
        var remote = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: remoteURL))) ?? [:]
        var downloaded = 0

        for (path, item) in files {
            let target = local.appendingPathComponent(path)
            if SyncPlan.tier(forPath: path) == .recording, !includeRecordings {
                if let link = item.webViewLink {
                    remote[path] = link
                    result.streamOnly.append(StreamLink(session: name, path: path, link: link))
                }
                continue
            }
            if let entry = index[path], entry.matches(item), fm.fileExists(atPath: target.path) { continue }
            progress("\(name)/\(path)")
            try await client.download(fileId: item.id, size: item.byteCount, to: target, chunkSize: chunkSize,
                                      sleep: sleep)
            index[path] = IndexEntry(item)
            remote[path] = nil
            downloaded += 1
            // Save after each file, so a quit keeps what arrived.
            try JSONEncoder().encode(index).write(to: indexURL, options: .atomic)
        }
        if remote.isEmpty {
            try? fm.removeItem(at: remoteURL)
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(remote).write(to: remoteURL, options: .atomic)
        }
        result.downloadedFiles += downloaded
        if !existed {
            result.copied.append(name)
        } else if downloaded > 0 {
            result.updated.append(name)
        } else {
            result.unchanged.append(name)
        }
    }

    /// The Drive link of a recording that stays in Drive, from `.annotate-remote.json`.
    public static func streamLinks(session folder: URL) -> [String: String] {
        let url = folder.appendingPathComponent(remoteName)
        return (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))) ?? [:]
    }
}
