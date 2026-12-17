import AnnotateCore
import Foundation

/// Saves the progress of one job while it runs, so a quit loses nothing.
public struct SyncRecorder: Sendable {
    public let store: SyncQueueStore
    public let jobId: String
    public let clock: @Sendable () -> UTCStamp

    public func job() throws -> SyncJob? { try store.load().job(jobId) }

    public func fileSynced(_ path: String, _ file: SyncedFile) throws {
        let now = clock()
        try store.update { $0.fileSynced(jobId, path: path, file: file, now: now) }
    }

    public func folderCreated(_ path: String, remoteId: String) throws {
        let now = clock()
        try store.update { $0.folderCreated(jobId, path: path, remoteId: remoteId, now: now) }
    }

    public func inFlight(_ upload: InFlightUpload?) throws {
        let now = clock()
        try store.update { $0.uploadProgressed(jobId, upload: upload, now: now) }
    }

    /// Forgets all remote ids, for example after the Drive folder was deleted.
    public func resetRemote() throws {
        let now = clock()
        try store.update { q in
            guard let i = q.jobs.firstIndex(where: { $0.id == jobId }) else { return }
            q.jobs[i].files = [:]
            q.jobs[i].remoteFolders = [:]
            q.jobs[i].inFlight = nil
            q.jobs[i].updatedAt = now
        }
    }
}

/// Moves one session folder to one destination.
public protocol SyncJobRunning: Sendable {
    /// Sends the files of `plan` that the job does not have yet. Records each
    /// file with `recorder`. Returns a link to the folder at the destination.
    func run(job: SyncJob, plan: [SyncPlan.Item], recorder: SyncRecorder,
             progress: @escaping @Sendable (Double) -> Void) async throws -> String?
}

/// Runs the persistent sync queue.
///
/// The app calls `enqueue` when a session ends and when its transcript is
/// added, `drain` on launch, on network change and at `nextWake`. The CLI
/// calls the same methods.
public actor SyncEngine {
    public let store: SyncQueueStore
    private let runners: [SyncDestination: any SyncJobRunning]
    private let clock: @Sendable () -> UTCStamp
    private var draining = false

    public init(store: SyncQueueStore, runners: [SyncDestination: any SyncJobRunning],
                clock: @escaping @Sendable () -> UTCStamp = { .now() }) {
        self.store = store
        self.runners = runners
        self.clock = clock
    }

    @discardableResult
    public func enqueue(folder: URL, destination: SyncDestination) throws -> String {
        // The agent demo is a made-up meeting. It stays on this Mac.
        if DemoSession.isDemo(folder: folder) { throw SyncFailure(.permanent, "The agent demo never syncs.") }
        let now = clock()
        return try store.update { $0.enqueue(folder: folder, destination: destination, now: now) }
    }

    public func queue() throws -> SyncQueue { try store.load() }

    /// Call once at launch: jobs that ran when the app quit run again.
    /// Does nothing while this engine drains: its running job is real.
    public func recoverAfterLaunch() throws {
        guard !draining else { return }
        let now = clock()
        try store.update { $0.recoverAfterLaunch(now: now) }
    }

    public func networkAvailable() throws {
        let now = clock()
        try store.update { $0.networkAvailable(now: now) }
    }

    /// The person allowed Keychain access: jobs that waited for it run again.
    public func keychainUnlocked() throws {
        let now = clock()
        try store.update { $0.keychainUnlocked(now: now) }
    }

    public func signedIn() throws {
        let now = clock()
        try store.update { $0.signedIn(now: now) }
    }

    public func retry(_ id: String? = nil) throws {
        let now = clock()
        try store.update { $0.retry(id, now: now) }
    }

    /// Waits until a drain that runs now ends.
    public func waitForDrain() async {
        while draining { try? await Task.sleep(nanoseconds: 200_000_000) }
    }

    /// Runs every job that is due, one at a time. Returns the jobs it ran, in their end state.
    /// - Parameter only: run only this job id.
    @discardableResult
    public func drain(only: String? = nil,
                      progress: @escaping @Sendable (String, Double) -> Void = { _, _ in }) async throws -> [SyncJob] {
        guard !draining else { return [] }
        draining = true
        defer { draining = false }
        var ran: [SyncJob] = []
        var seen: Set<String> = []
        while true {
            let now = clock()
            let queue = try store.load()
            let due = queue.jobs.filter { job in
                guard only == nil || job.id == only, !seen.contains(job.id) else { return false }
                switch job.state {
                case .queued: return true
                case .retrying: return (job.retryAt ?? now) <= now
                default: return false
                }
            }.min { $0.enqueuedAt < $1.enqueuedAt }
            guard let job = due else { break }
            seen.insert(job.id)
            ran.append(try await run(job, progress: progress))
        }
        return ran
    }

    /// Runs one job now, whatever its state, and returns its end state.
    public func run(_ job: SyncJob, progress: @escaping @Sendable (String, Double) -> Void) async throws -> SyncJob {
        let id = job.id
        let started = clock()
        try store.update { $0.started(id, now: started) }
        do {
            guard let runner = runners[job.destination] else {
                throw SyncFailure(.permanent, "No runner for \(job.destination.rawValue)")
            }
            let folder = URL(fileURLWithPath: job.folderPath, isDirectory: true)
            guard FileManager.default.fileExists(atPath: folder.path) else {
                throw SyncFailure(.permanent, "The session folder is gone: \(folder.path)")
            }
            let plan = try SyncPlan.items(in: folder)
            let recorder = SyncRecorder(store: store, jobId: id, clock: clock)
            let current = try recorder.job() ?? job
            progress(id, current.progress(in: plan))
            let link = try await runner.run(job: current, plan: plan, recorder: recorder) { progress(id, $0) }
            let now = clock()
            try store.update { $0.succeeded(id, link: link, now: now) }
            progress(id, 1)
        } catch {
            let failure = (error as? SyncFailure) ?? DriveError.from(error).failure
            let now = clock()
            try store.update { $0.failed(id, failure, now: now) }
        }
        return try store.load().job(id) ?? job
    }
}

/// `SessionSyncing` for the app: enqueue, run now, and return the link.
public struct QueuedSessionSync: SessionSyncing {
    public let engine: SyncEngine
    public let destination: SyncDestination

    public init(engine: SyncEngine, destination: SyncDestination) {
        self.engine = engine
        self.destination = destination
    }

    public func sync(sessionFolder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL? {
        let id = try await engine.enqueue(folder: sessionFolder, destination: destination)
        let jobs = try await engine.drain(only: id) { _, p in progress(p) }
        guard let job = jobs.first(where: { $0.id == id }) else { return nil }
        if job.state != .done, let error = job.lastError { throw error }
        return job.link.flatMap(URL.init(string:))
    }
}
