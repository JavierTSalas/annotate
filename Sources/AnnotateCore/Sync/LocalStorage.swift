import Foundation

/// What stays on this Mac. Sessions newer than `keepDays` keep every file.
/// In older sessions, recordings and files of at least `minFileBytes` can
/// leave the Mac once the sync has verified them at the destination. They
/// come back on demand.
public struct StoragePolicy: Codable, Equatable, Sendable {
    public var keepDays: Int
    public var minFileBytes: Int64
    /// Offload old sessions without asking, after each sync.
    public var autoOffload: Bool

    public init(keepDays: Int = 30, minFileBytes: Int64 = 20 * 1024 * 1024, autoOffload: Bool = true) {
        self.keepDays = keepDays
        self.minFileBytes = minFileBytes
        self.autoOffload = autoOffload
    }

    /// True when the session is older than `keepDays` at `now`.
    public func isOld(startedAt: UTCStamp, now: UTCStamp) -> Bool {
        now.milliseconds(since: startedAt) > Int64(keepDays) * 86_400_000
    }

    /// True when the file kind or size lets it leave the Mac.
    public func canOffload(path: String, size: Int64) -> Bool {
        SyncPlan.tier(forPath: path) == .recording || size >= minFileBytes
    }
}

/// A file that left the Mac and lives only at the sync destination.
public struct OffloadedFile: Codable, Equatable, Sendable {
    /// The fingerprint of the local file when it left. A fetch restores
    /// it, so the sync does not upload the file again.
    public var fingerprint: FileFingerprint
    /// Lowercase hex MD5 of the content, when known.
    public var md5: String?
    public var destination: SyncDestination
    /// The Drive file id (Google sign-in mode).
    public var remoteId: String?
    /// The full path of the copy (Drive-folder mode).
    public var remotePath: String?
    public var offloadedAt: UTCStamp

    public init(fingerprint: FileFingerprint, md5: String?, destination: SyncDestination, remoteId: String? = nil,
                remotePath: String? = nil, offloadedAt: UTCStamp) {
        self.fingerprint = fingerprint
        self.md5 = md5
        self.destination = destination
        self.remoteId = remoteId
        self.remotePath = remotePath
        self.offloadedAt = offloadedAt
    }
}

/// `.annotate-offloaded.json` in a session folder: the files that live only
/// at the destination. It is hidden, so the sync never uploads it.
public struct OffloadManifest: Codable, Equatable, Sendable {
    public static let fileName = ".annotate-offloaded.json"

    /// Path inside the session folder, with `/` as separator.
    public var files: [String: OffloadedFile]

    public init(files: [String: OffloadedFile] = [:]) {
        self.files = files
    }

    public var totalBytes: Int64 { files.values.reduce(0) { $0 + $1.fingerprint.size } }

    public static func url(in folder: URL) -> URL { folder.appendingPathComponent(fileName) }

    /// An empty manifest when the file does not exist.
    public static func load(folder: URL) -> OffloadManifest {
        guard let data = try? Data(contentsOf: url(in: folder)),
              let manifest = try? AnnotateJSON.decoder().decode(OffloadManifest.self, from: data) else {
            return OffloadManifest()
        }
        return manifest
    }

    /// Writes the manifest, or deletes the file when it is empty.
    public func save(folder: URL) throws {
        let target = Self.url(in: folder)
        if files.isEmpty {
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            return
        }
        try AnnotateJSON.encoder().encode(self).write(to: target, options: .atomic)
    }
}
