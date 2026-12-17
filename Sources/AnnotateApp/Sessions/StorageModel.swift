import AnnotateCore
import AnnotateDrive
import AppKit
import Observation

/// What the Storage page needs from the Drive layer. `StorageManager` is the
/// real one. Tests use a fake.
protocol StorageBackend: Sendable {
    func report() async throws -> StorageReport
    func offload(session: URL, force: Bool) async throws -> OffloadResult
    func autoOffload() async -> [OffloadResult]
    func fetch(session: URL, paths: [String]?, progress: @escaping @Sendable (Double) -> Void) async throws -> [String]
    func streamLink(session: URL, path: String) -> URL?
    /// Reads parts of a recording that is in Drive only. Nil when it is not in Drive.
    func stream(session: URL, path: String) -> RangeCache?
    func setPolicy(_ policy: StoragePolicy) async
    /// Queues the sessions that are not synced, and runs the queue. Nil when sync is off.
    func syncAll(folders: [URL]) async throws -> Int?
}

struct DriveStorageBackend: StorageBackend {
    let manager: StorageManager
    private let auth: GoogleAuth

    init(settings: AnnotateSettings, root: URL) {
        let sync = DriveSync(settings: settings)
        auth = sync.auth
        manager = StorageManager(sync: sync, policy: settings.storagePolicy, root: root)
    }

    func report() async throws -> StorageReport { try await manager.report() }
    func offload(session: URL, force: Bool) async throws -> OffloadResult {
        try await manager.offload(session: session, force: force)
    }
    func autoOffload() async -> [OffloadResult] { await manager.autoOffload() }
    func fetch(session: URL, paths: [String]?, progress: @escaping @Sendable (Double) -> Void) async throws -> [String] {
        try await manager.fetch(session: session, paths: paths, progress: progress)
    }
    func streamLink(session: URL, path: String) -> URL? { manager.streamLink(session: session, path: path) }
    func stream(session: URL, path: String) -> RangeCache? {
        guard let entry = OffloadManifest.load(folder: session).files[path], let id = entry.remoteId else { return nil }
        let client = DriveClient(auth: auth)
        RangeCache.trim(folder: DriveStream.folder, limit: 2 << 30)
        return RangeCache(name: id, size: entry.fingerprint.size, folder: DriveStream.folder) { range in
            try await client.read(fileId: id, range: range)
        }
    }
    func setPolicy(_ policy: StoragePolicy) async { await manager.setPolicy(policy) }

    func syncAll(folders: [URL]) async throws -> Int? {
        let sync = await manager.sync
        guard let destination = sync.destination else { return nil }
        let engine = sync.engine
        for folder in folders where !DemoSession.isDemo(folder: folder) { try await engine.enqueue(folder: folder, destination: destination) }
        return try await engine.drain().count
    }
}

/// The Storage page: space used, what can leave this Mac, and the actions.
@MainActor
@Observable
final class StorageModel {
    enum Status: Equatable {
        case idle, loading, ready
        case failed(String)
    }

    private(set) var report: StorageReport?
    private(set) var status: Status = .idle
    /// Session ids with an action in flight, and the download progress of each.
    private(set) var busy: [String: Double] = [:]
    private(set) var notice: String?
    private(set) var freeDiskBytes: Int64?
    @ObservationIgnored private let backend: any StorageBackend
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let root: URL
    @ObservationIgnored private var fetches: [String: Task<Void, Never>] = [:]
    /// Runs after files move, so the library and the open review read the folder again.
    @ObservationIgnored var onChange: (() -> Void)?

    init(backend: any StorageBackend, settings: SettingsStore = .shared, root: URL) {
        self.backend = backend
        self.settings = settings
        self.root = root
    }

    var keepDays: Int { settings.settings.storageKeepDays }
    var autoOffload: Bool { settings.settings.storageAutoOffload }

    static let keepChoices = [7, 14, 30, 60, 90, 365]

    func setKeepDays(_ days: Int) {
        settings.update { $0.storageKeepDays = days }
        applyPolicy()
    }

    func setAutoOffload(_ on: Bool) {
        settings.update { $0.storageAutoOffload = on }
        applyPolicy()
    }

    private func applyPolicy() {
        let policy = settings.settings.storagePolicy
        let backend = self.backend
        Task {
            await backend.setPolicy(policy)
            await load()
        }
    }

    func load() async {
        if report == nil { status = .loading }
        do {
            report = try await backend.report()
            status = .ready
        } catch {
            status = .failed("\(error)")
        }
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        freeDiskBytes = values?.volumeAvailableCapacityForImportantUsage
    }

    /// Sessions that are not synced yet: never queued, or failed.
    var unsynced: [SessionStorage] {
        (report?.sessions ?? []).filter { $0.syncState == nil || $0.syncState == .failed }
    }

    func freeUp(_ s: SessionStorage, force: Bool = false) {
        run(s.sessionId) { backend in
            let r = try await backend.offload(session: URL(fileURLWithPath: s.folder), force: force)
            return r.freedBytes > 0 ? "Freed \(Self.bytes(r.freedBytes)) from \(s.title ?? s.sessionId)."
                : "Nothing to free in \(s.title ?? s.sessionId)" + (r.skipped.values.first.map { ": \($0)" } ?? ".")
        }
    }

    func freeUpAll() {
        run("*") { backend in
            let results = await backend.autoOffload()
            let freed = results.reduce(Int64(0)) { $0 + $1.freedBytes }
            return freed > 0 ? "Freed \(Self.bytes(freed)). The files stay in Drive." : "Nothing to free. Older sessions must be synced first."
        }
    }

    func download(_ s: SessionStorage) {
        download(id: s.sessionId, folder: URL(fileURLWithPath: s.folder), title: s.title ?? s.sessionId)
    }

    func download(id: String, folder: URL, title: String) {
        let backend = self.backend
        guard fetches[id] == nil else { return }
        busy[id] = 0
        fetches[id] = Task { [weak self] in
            do {
                _ = try await backend.fetch(session: folder, paths: nil) { p in
                    Task { @MainActor in self?.busy[id] = p }
                }
                self?.notice = "Downloaded \(title)."
            } catch is CancellationError {
                self?.notice = "Download stopped. It continues next time."
            } catch {
                self?.notice = "\(error)"
            }
            self?.fetches[id] = nil
            self?.busy[id] = nil
            await self?.load()
            self?.onChange?()
        }
    }

    func cancelDownload(_ id: String) { fetches[id]?.cancel() }

    func syncAll() {
        let folders = unsynced.map { URL(fileURLWithPath: $0.folder) }
        run("sync") { backend in
            guard let ran = try await backend.syncAll(folders: folders) else {
                return "Sync is off. Turn it on in Settings > Sessions & Drive."
            }
            return ran == 0 ? "Everything is synced." : "Synced \(ran) session\(ran == 1 ? "" : "s")."
        }
    }

    func streamLink(folder: URL, path: String) -> URL? {
        backend.streamLink(session: folder, path: path)
    }

    /// Where a recording that left the sessions folder plays from.
    enum Source { case file(URL), drive(DriveStream) }

    /// The recording of a session when it moved to Drive, ready to play.
    func stream(_ folder: URL, _ review: SessionReview) -> Source? {
        guard review.recordingURL == nil, let file = review.recording?.file else { return nil }
        if let stream = backend.stream(session: folder, path: file) { return .drive(DriveStream(cache: stream, file: file)) }
        // With Google Drive for desktop, the copy is a file on this Mac.
        guard let copy = OffloadManifest.load(folder: folder).files[file]?.remotePath,
              FileManager.default.fileExists(atPath: copy) else { return nil }
        return .file(URL(fileURLWithPath: copy))
    }

    private func run(_ key: String, _ work: @escaping @Sendable (any StorageBackend) async throws -> String) {
        guard busy[key] == nil else { return }
        busy[key] = -1
        let backend = self.backend
        Task { [weak self] in
            do {
                let message = try await work(backend)
                self?.notice = message
            } catch {
                self?.notice = "\(error)"
            }
            self?.busy[key] = nil
            await self?.load()
            self?.onChange?()
        }
    }

    nonisolated static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}
