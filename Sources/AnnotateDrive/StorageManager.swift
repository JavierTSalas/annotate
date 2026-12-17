import AnnotateCore
import CryptoKit
import Foundation

/// Where one file of a session is.
public enum StoredLocation: String, Codable, Sendable {
    /// On this Mac, and synced with the same fingerprint.
    case local
    /// On this Mac, not synced yet (or changed since the sync).
    case localNotSynced = "local_not_synced"
    /// Only at the sync destination. `StorageManager.fetch` brings it back.
    case offloaded
}

public struct StoredFile: Codable, Equatable, Sendable {
    /// What the file is, for grouping on the Storage page.
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// Screen recording or audio.
        case recording
        /// Any other file of at least the policy's `minFileBytes`.
        case large
        case screenshot
        /// Session text: SESSION.md, JSON, transcript, review page.
        case text
    }

    public var path: String
    public var size: Int64
    public var kind: Kind
    public var location: StoredLocation
    /// True when the file may leave the Mac now (old session, synced, big enough).
    public var reclaimable: Bool
}

public struct SessionStorage: Codable, Equatable, Sendable {
    public var sessionId: String
    public var folder: String
    public var title: String?
    public var startedAt: UTCStamp
    public var ageDays: Int
    /// Older than the policy's `keepDays`.
    public var isOld: Bool
    public var localBytes: Int64
    public var offloadedBytes: Int64
    public var reclaimableBytes: Int64
    /// The sync job state, or nil when the session was never queued.
    public var syncState: SyncJob.State?
    public var link: String?
    public var files: [StoredFile]
}

public struct StorageReport: Codable, Equatable, Sendable {
    public var policy: StoragePolicy
    public var totalLocalBytes: Int64
    public var totalOffloadedBytes: Int64
    public var reclaimableBytes: Int64
    public var sessions: [SessionStorage]
}

public struct OffloadResult: Codable, Equatable, Sendable {
    public var sessionId: String
    public var freedBytes: Int64 = 0
    public var offloaded: [String] = []
    /// Path to the reason it stayed.
    public var skipped: [String: String] = [:]
}

/// Keeps recent sessions whole on this Mac, moves the big files of old
/// sessions to the sync destination, and brings them back on demand.
///
/// A file leaves only when the sync job is done, the local fingerprint
/// matches the synced one, and the copy at the destination checks out:
/// in Google mode Drive's MD5 and size must match the local file; in
/// Drive-folder mode the copy must exist with the same size.
public actor StorageManager {
    public let sync: DriveSync
    public var policy: StoragePolicy
    private let root: URL
    private let clock: @Sendable () -> UTCStamp

    /// What the app calls: the sync and the policy from the saved settings.
    /// Pass the app's one `DriveSync` when it has one, so one engine owns the queue.
    public init(settings: AnnotateSettings, sync: DriveSync? = nil) {
        self.init(sync: sync ?? DriveSync(settings: settings), policy: settings.storagePolicy)
    }

    public init(sync: DriveSync, policy: StoragePolicy = StoragePolicy(), root: URL? = nil,
                clock: @escaping @Sendable () -> UTCStamp = { .now() }) {
        self.sync = sync
        self.policy = policy
        self.root = root ?? sync.settings.sessionsRootURL
        self.clock = clock
    }

    public func setPolicy(_ policy: StoragePolicy) { self.policy = policy }

    // MARK: Report

    /// Every session folder under the sessions root, newest first.
    public func report() async throws -> StorageReport {
        let queue = try await sync.engine.queue()
        var sessions: [SessionStorage] = []
        for folder in sessionFolders() {
            if let s = try? describe(folder: folder, queue: queue) { sessions.append(s) }
        }
        sessions.sort { $0.startedAt > $1.startedAt }
        return StorageReport(policy: policy,
                             totalLocalBytes: sessions.reduce(0) { $0 + $1.localBytes },
                             totalOffloadedBytes: sessions.reduce(0) { $0 + $1.offloadedBytes },
                             reclaimableBytes: sessions.reduce(0) { $0 + $1.reclaimableBytes },
                             sessions: sessions)
    }

    /// One session.
    public func report(session folder: URL) async throws -> SessionStorage {
        try describe(folder: folder, queue: try await sync.engine.queue())
    }

    func sessionFolders() -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles]) else { return [] }
        return entries.filter {
            fm.fileExists(atPath: $0.appendingPathComponent(SessionStore.manifestName).path) && !DemoSession.isDemo(folder: $0)
        }
    }

    func job(for sessionId: String, in queue: SyncQueue) -> SyncJob? {
        let jobs = queue.jobs.filter { $0.sessionId == sessionId }
        if let d = sync.destination, let preferred = jobs.first(where: { $0.destination == d }) { return preferred }
        return jobs.first { $0.state == .done } ?? jobs.first
    }

    func kind(path: String, size: Int64) -> StoredFile.Kind {
        switch SyncPlan.tier(forPath: path) {
        case .recording: return .recording
        case _ where size >= policy.minFileBytes: return .large
        case .screenshot: return .screenshot
        case .text: return .text
        }
    }

    func describe(folder: URL, queue: SyncQueue) throws -> SessionStorage {
        let manifest = try SessionStore.load(folder: folder)
        let now = clock()
        let old = policy.isOld(startedAt: manifest.startedAt, now: now)
        let job = job(for: manifest.id, in: queue)
        let offloaded = OffloadManifest.load(folder: folder)
        var files: [StoredFile] = []
        for item in try SyncPlan.items(in: folder) {
            let synced = job?.files[item.path].map { $0.fingerprint == item.fingerprint } ?? false
            let reclaimable = old && synced && job?.state == .done
                && policy.canOffload(path: item.path, size: item.fingerprint.size)
            files.append(StoredFile(path: item.path, size: item.fingerprint.size,
                                    kind: kind(path: item.path, size: item.fingerprint.size),
                                    location: synced ? .local : .localNotSynced, reclaimable: reclaimable))
        }
        for (path, file) in offloaded.files where !files.contains(where: { $0.path == path }) {
            files.append(StoredFile(path: path, size: file.fingerprint.size,
                                    kind: kind(path: path, size: file.fingerprint.size),
                                    location: .offloaded, reclaimable: false))
        }
        files.sort { (SyncPlan.tier(forPath: $0.path), $0.path) < (SyncPlan.tier(forPath: $1.path), $1.path) }
        let local = files.filter { $0.location != .offloaded }
        return SessionStorage(
            sessionId: manifest.id, folder: folder.path, title: manifest.title, startedAt: manifest.startedAt,
            ageDays: Int(now.milliseconds(since: manifest.startedAt) / 86_400_000), isOld: old,
            localBytes: local.reduce(0) { $0 + $1.size }, offloadedBytes: offloaded.totalBytes,
            reclaimableBytes: files.filter(\.reclaimable).reduce(0) { $0 + $1.size },
            syncState: job?.state, link: job?.driveFolderLink, files: files)
    }

    // MARK: Offload

    /// Moves files of one session to the destination. Without `paths`, every
    /// reclaimable file. `force` also takes files of a session newer than `keepDays`.
    public func offload(session folder: URL, paths: [String]? = nil, force: Bool = false) async throws -> OffloadResult {
        let manifest = try SessionStore.load(folder: folder)
        var result = OffloadResult(sessionId: manifest.id)
        let queue = try await sync.engine.queue()
        guard let job = job(for: manifest.id, in: queue), job.state == .done else {
            for p in paths ?? [] { result.skipped[p] = "the session is not synced yet" }
            return result
        }
        let old = policy.isOld(startedAt: manifest.startedAt, now: clock())
        var record = OffloadManifest.load(folder: folder)
        let items = try SyncPlan.items(in: folder)
        let wanted = paths.map(Set.init)
        for item in items {
            if let wanted, !wanted.contains(item.path) { continue }
            if wanted == nil {
                guard old || force, policy.canOffload(path: item.path, size: item.fingerprint.size) else { continue }
            }
            if !old && !force { result.skipped[item.path] = "the session is newer than \(policy.keepDays) days"; continue }
            guard let synced = job.files[item.path], synced.fingerprint == item.fingerprint else {
                result.skipped[item.path] = "the file changed since the last sync"
                continue
            }
            let local = folder.appendingPathComponent(item.path)
            do {
                let entry = try await verifiedCopy(of: local, item: item, synced: synced, job: job)
                record.files[item.path] = entry
                try record.save(folder: folder)
                try FileManager.default.removeItem(at: local)
                result.offloaded.append(item.path)
                result.freedBytes += item.fingerprint.size
            } catch {
                result.skipped[item.path] = DriveError.from(error).description
            }
        }
        for p in paths ?? [] where !items.contains(where: { $0.path == p }) && result.skipped[p] == nil {
            result.skipped[p] = record.files[p] != nil ? "already offloaded" : "no such file"
        }
        return result
    }

    /// Offloads every old session, when the policy allows it.
    public func autoOffload() async -> [OffloadResult] {
        guard policy.autoOffload else { return [] }
        var results: [OffloadResult] = []
        for folder in sessionFolders() {
            guard let m = try? SessionStore.load(folder: folder), policy.isOld(startedAt: m.startedAt, now: clock()),
                  let r = try? await offload(session: folder), !r.offloaded.isEmpty || !r.skipped.isEmpty else { continue }
            results.append(r)
        }
        return results
    }

    func verifiedCopy(of local: URL, item: SyncPlan.Item, synced: SyncedFile, job: SyncJob) async throws -> OffloadedFile {
        let now = clock()
        switch job.destination {
        case .google:
            guard let id = synced.remoteId else { throw SyncFailure(.permanent, "no Drive id for \(item.path)") }
            guard let remote = try await DriveClient(auth: sync.auth).item(id: id) else {
                throw SyncFailure(.permanent, "Drive no longer has \(item.path); sync it again first")
            }
            let md5 = try Self.md5(of: local)
            guard remote.byteCount == item.fingerprint.size, remote.md5Checksum?.lowercased() == md5 else {
                throw SyncFailure(.permanent, "the Drive copy of \(item.path) does not match; sync it again first")
            }
            return OffloadedFile(fingerprint: item.fingerprint, md5: md5, destination: .google, remoteId: id,
                                 offloadedAt: now)
        case .driveFolder:
            let copy = try driveFolderCopy(job: job, path: item.path)
            let size = (try? FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? NSNumber)?.int64Value
            guard size == item.fingerprint.size else {
                throw SyncFailure(.permanent, "the Drive folder copy of \(item.path) is missing or differs")
            }
            return OffloadedFile(fingerprint: item.fingerprint, md5: nil, destination: .driveFolder,
                                 remotePath: copy.path, offloadedAt: now)
        }
    }

    func driveFolderCopy(job: SyncJob, path: String) throws -> URL {
        if let link = job.link, let url = URL(string: link), url.isFileURL { return url.appendingPathComponent(path) }
        guard let container = DriveFolderRunner.sessionsFolder(chosen: sync.drive.syncFolderURL) else {
            throw SyncFailure(.permanent, "Google Drive for desktop is not found")
        }
        return container.appendingPathComponent(job.sessionId).appendingPathComponent(path)
    }

    // MARK: Fetch

    /// Brings offloaded files back. Without `paths`, all of them. The file gets
    /// its old modification time back, so the next sync does not upload it again.
    /// Progress goes from 0 to 1 over all bytes. Cancel the task to stop: the
    /// partial download stays, and the next fetch continues from it.
    public func fetch(session folder: URL, paths: [String]? = nil,
                      progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [String] {
        var record = OffloadManifest.load(folder: folder)
        let wanted = (paths ?? Array(record.files.keys)).sorted()
        let total = max(1, wanted.compactMap { record.files[$0]?.fingerprint.size }.reduce(0, +))
        var done: Int64 = 0
        var fetched: [String] = []
        for path in wanted {
            try Task.checkCancellation()
            guard let entry = record.files[path] else { continue }
            let target = folder.appendingPathComponent(path)
            switch entry.destination {
            case .google:
                guard let id = entry.remoteId else { throw SyncFailure(.permanent, "no Drive id for \(path)") }
                let base = done
                try await DriveClient(auth: sync.auth).download(fileId: id, size: entry.fingerprint.size, to: target,
                                                                progress: { progress(Double(base + $0) / Double(total)) })
                if let md5 = entry.md5, try Self.md5(of: target) != md5 {
                    try? FileManager.default.removeItem(at: target)
                    throw SyncFailure(.permanent, "the downloaded \(path) does not match; try again")
                }
            case .driveFolder:
                guard let source = entry.remotePath else { throw SyncFailure(.permanent, "no copy path for \(path)") }
                let fm = FileManager.default
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let partial = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).annotate-partial")
                try? fm.removeItem(at: partial)
                try fm.copyItem(at: URL(fileURLWithPath: source), to: partial)
                if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                try fm.moveItem(at: partial, to: target)
            }
            let date = Date(timeIntervalSince1970: Double(entry.fingerprint.modifiedMs) / 1000)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
            record.files[path] = nil
            try record.save(folder: folder)
            fetched.append(path)
            done += entry.fingerprint.size
            progress(Double(done) / Double(total))
        }
        return fetched
    }

    /// A Drive link that plays an offloaded file in the browser without a download.
    public nonisolated func streamLink(session folder: URL, path: String) -> URL? {
        guard let entry = OffloadManifest.load(folder: folder).files[path] else { return nil }
        if let id = entry.remoteId { return URL(string: "https://drive.google.com/file/d/\(id)/view") }
        return entry.remotePath.map { URL(fileURLWithPath: $0) }
    }

    // MARK: Helpers

    /// Lowercase hex MD5, read in 8 MiB blocks.
    static func md5(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = Insecure.MD5()
        while let block = try handle.read(upToCount: 8 * 1024 * 1024), !block.isEmpty {
            hasher.update(data: block)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
