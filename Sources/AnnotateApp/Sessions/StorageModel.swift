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
    func syncAll(folders: [URL]) async throws -> SyncRun?
    /// The Google sign-in. Never shows a system dialog.
    func signIn() async -> GoogleSignInState
    /// Asks the person to let Annotate read its Google sign-in. Only for a click.
    func allow() async -> Bool
}

/// What a run of the sync did, and what still waits after it.
struct SyncRun: Equatable, Sendable {
    /// Sessions that reached Drive in this run.
    var synced = 0
    /// Sessions that wait for the person's OK to read the Google sign-in.
    var needOK = 0
    /// Sessions that wait for the network, for Google, or for a new sign-in.
    var waiting = 0
    var failed = 0

    init(synced: Int = 0, needOK: Int = 0, waiting: Int = 0, failed: Int = 0) {
        self.synced = synced
        self.needOK = needOK
        self.waiting = waiting
        self.failed = failed
    }

    /// Counts the jobs after a run. `doneBefore` holds the ids that were in Drive already.
    init(jobs: [SyncJob], doneBefore: Set<String>) {
        for job in jobs {
            switch job.state {
            case .done: if !doneBefore.contains(job.id) { synced += 1 }
            case .waitingForKeychain: needOK += 1
            case .failed: failed += 1
            case .queued, .running, .retrying, .waitingForNetwork, .waitingForSignIn: waiting += 1
            }
        }
    }

    static let allSynced = "Everything is synced."

    /// One line for the person. Only sessions that are in Drive count as synced.
    var message: String { message(notInDrive: 0) }

    /// The line after a run. `left` counts the sessions that were never sent to Drive and that
    /// this run did not take, for example after Allow, which sends only what waited. With one
    /// of them the line does not say that everything is synced: the button beside it says
    /// "Sync 11 now".
    func message(notInDrive left: Int) -> String {
        func sessions(_ n: Int) -> String { "\(n) session\(n == 1 ? "" : "s")" }
        var parts: [String] = []
        if synced > 0 { parts.append("Synced \(sessions(synced)).") }
        if needOK > 0 { parts.append("\(sessions(needOK)) wait\(needOK == 1 ? "s" : "") for your OK to read the Google sign-in.") }
        if waiting > 0 { parts.append("\(sessions(waiting)) wait\(waiting == 1 ? "s" : "") for the network or for Google.") }
        if failed > 0 { parts.append("\(sessions(failed)) did not sync. Try again.") }
        if left > 0 {
            let verb = left == 1 ? "is" : "are"
            parts.append(parts.isEmpty ? "\(sessions(left)) \(verb) not in Drive yet." : "\(left) more \(verb) not in Drive yet.")
        }
        return parts.isEmpty ? Self.allSynced : parts.joined(separator: " ")
    }
}

struct DriveStorageBackend: StorageBackend {
    let manager: StorageManager
    private let auth: GoogleAuth
    /// False in a test that gave no store of its own: it must not reach the Keychain of the person.
    private let readsSignIn: Bool

    /// Uses the app's one sync, so that one engine owns the list of uploads and one Allow serves every page.
    @MainActor
    init(settings: AnnotateSettings, root: URL) {
        let test = NSClassFromString("XCTestCase") != nil
        self.init(sync: PostSession.shared?.driveSync(for: settings) ?? DriveSync(settings: settings),
                  policy: settings.storagePolicy, root: root,
                  readsSignIn: !test || !(ProcessInfo.processInfo.environment["ANNOTATE_TOKEN_FILE"] ?? "").isEmpty)
    }

    init(sync: DriveSync, policy: StoragePolicy, root: URL, readsSignIn: Bool = true) {
        self.readsSignIn = readsSignIn
        auth = sync.auth
        manager = StorageManager(sync: sync, policy: policy, root: root)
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

    func syncAll(folders: [URL]) async throws -> SyncRun? {
        let sync = await manager.sync
        guard let destination = sync.destination else { return nil }
        let engine = sync.engine
        // A run that an Allow started may be in work: this one would run nothing beside it.
        await engine.waitForDrain()
        let doneBefore = Set(try await engine.queue().jobs.filter { $0.state == .done }.map(\.id))
        for folder in folders where !DemoSession.isDemo(folder: folder) { try await engine.enqueue(folder: folder, destination: destination) }
        // Sessions that waited for the sign-in run again when Annotate can read it now.
        if destination == .google, try await sync.syncReport().keychain == .ok { try await engine.keychainUnlocked() }
        try await engine.drain()
        // If another run took the work first, wait for it, then run what it left.
        await engine.waitForDrain()
        try await engine.drain()
        return SyncRun(jobs: try await engine.queue().jobs, doneBefore: doneBefore)
    }

    func signIn() async -> GoogleSignInState {
        let sync = await manager.sync
        // The folder of Google Drive for desktop needs no sign-in.
        guard readsSignIn, sync.destination == .google, let report = try? await sync.syncReport() else { return .ok }
        switch report.keychain {
        case .ok: return .ok
        case .needsAccess: return .needsOK
        case .none: return GoogleSignInState.none
        }
    }

    func allow() async -> Bool {
        await KeychainAccessPrompt.ask(sync: await manager.sync)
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
    /// With `needsOK`, the page shows the Allow button, and "Sync now" asks first.
    private(set) var signIn: GoogleSignInState = .ok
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
            // The line of an older run is no longer true when a session is not in Drive now.
            if notice == SyncRun.allSynced, !unsynced.isEmpty { notice = nil }
        } catch {
            status = .failed("\(error)")
        }
        signIn = await backend.signIn()
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        freeDiskBytes = values?.volumeAvailableCapacityForImportantUsage
    }

    /// Sessions that are not synced yet: never queued, or failed.
    var unsynced: [SessionStorage] {
        (report?.sessions ?? []).filter { $0.syncState == nil || $0.syncState == .failed }
    }

    /// The sessions that were never sent to Drive: the list of uploads has no entry for them.
    nonisolated static func neverSent(_ report: StorageReport?) -> Int {
        (report?.sessions ?? []).filter { $0.syncState == nil }.count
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

    nonisolated static let syncOff = "Sync is off. Turn it on in Settings > Sessions & Drive."

    /// "Sync now". With a sign-in that Annotate cannot read yet, it asks first: the same question as Allow.
    func syncAll() {
        let folders = unsynced.map { URL(fileURLWithPath: $0.folder) }
        run("sync") { backend in
            if await backend.signIn() == .needsOK {
                guard await backend.allow() else { return "Nothing was synced. \(GoogleSignInState.needsOKText)." }
            }
            guard let ran = try await backend.syncAll(folders: folders) else { return Self.syncOff }
            return ran.message(notInDrive: Self.neverSent(try? await backend.report()))
        }
    }

    /// The Allow button: the one question, then the sessions that waited go to Drive.
    func allow() {
        run("sync") { backend in
            guard await backend.allow() else { return nil }
            // Allow sends what waited for the OK. Sessions that were never sent stay for "Sync now",
            // and the line says so.
            guard let ran = try await backend.syncAll(folders: []) else { return nil }
            return ran.message(notInDrive: Self.neverSent(try? await backend.report()))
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

    /// Runs one action at a time for a key. The text that the work returns shows on the page.
    private func run(_ key: String, _ work: @escaping @Sendable (any StorageBackend) async throws -> String?) {
        guard busy[key] == nil else { return }
        busy[key] = -1
        let backend = self.backend
        Task { [weak self] in
            do {
                if let message = try await work(backend) { self?.notice = message }
            } catch {
                self?.notice = "\(error)"
            }
            // The action is done when the page shows its result: the spinner ends with the new state.
            await self?.load()
            self?.busy[key] = nil
            self?.onChange?()
        }
    }

    /// "0 KB", never "Zero KB", so that the numbers of the page read alike.
    nonisolated static func bytes(_ n: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: n)
    }
}
