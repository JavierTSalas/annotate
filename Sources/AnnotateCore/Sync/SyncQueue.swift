import Foundation

/// Where a session goes.
public enum SyncDestination: String, Codable, Sendable, CaseIterable {
    /// Upload through the Drive API after a Google sign-in.
    case google
    /// Copy into the local Google Drive for desktop folder.
    case driveFolder = "drive_folder"

    /// The destination of a sync mode. Nil when sync is off.
    public init?(_ mode: AnnotateSettings.SyncMode) {
        switch mode {
        case .off: return nil
        case .googleSignIn: self = .google
        case .driveFolder: self = .driveFolder
        }
    }

    public var mode: AnnotateSettings.SyncMode {
        switch self {
        case .google: return .googleSignIn
        case .driveFolder: return .driveFolder
        }
    }
}

/// Why one sync attempt failed. The kind decides what the queue does next.
public struct SyncFailure: Codable, Equatable, Sendable, Error, CustomStringConvertible {
    public enum Kind: String, Codable, Sendable {
        /// Server error, rate limit or timeout. Retry with backoff.
        case transient
        /// No network. Wait for `networkAvailable`, then retry.
        case offline
        /// Not signed in, or the sign-in expired. Wait for `signedIn`.
        case auth
        /// The sign-in is in the Keychain, but reading it needs the person's
        /// OK in a system dialog. Wait for `keychainUnlocked`.
        case keychain
        /// Retrying does not help: the folder is gone, Drive is full.
        case permanent
    }

    public var kind: Kind
    public var message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }

    public var description: String { "\(kind.rawValue): \(message)" }
}

/// What the destination knows about one uploaded file.
public struct SyncedFile: Codable, Equatable, Sendable {
    /// The fingerprint of the local file when it was uploaded.
    public var fingerprint: FileFingerprint
    /// The id of the file at the destination, for example a Drive file id.
    public var remoteId: String?

    public init(fingerprint: FileFingerprint, remoteId: String? = nil) {
        self.fingerprint = fingerprint
        self.remoteId = remoteId
    }
}

/// An upload that started and did not finish. It survives quit, so a large
/// recording continues from the last confirmed byte.
public struct InFlightUpload: Codable, Equatable, Sendable {
    public var path: String
    public var fingerprint: FileFingerprint
    /// The resumable session URL. Google keeps it for one week.
    public var sessionUrl: String
    public var startedAt: UTCStamp
    /// Bytes that the destination confirmed.
    public var confirmedBytes: Int64

    public init(path: String, fingerprint: FileFingerprint, sessionUrl: String, startedAt: UTCStamp,
                confirmedBytes: Int64 = 0) {
        self.path = path
        self.fingerprint = fingerprint
        self.sessionUrl = sessionUrl
        self.startedAt = startedAt
        self.confirmedBytes = confirmedBytes
    }
}

/// One session folder on its way to one destination.
public struct SyncJob: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        /// Ready to run.
        case queued
        /// A worker runs it now. After a relaunch, `recoverAfterLaunch` sets it back to `queued`.
        case running
        /// A transient failure. Runs again at `retryAt`.
        case retrying
        /// Waits until the network is back.
        case waitingForNetwork = "waiting_for_network"
        /// Waits until the person signs in again.
        case waitingForSignIn = "waiting_for_sign_in"
        /// Waits until the person allows Annotate to read its sign-in in the Keychain.
        case waitingForKeychain = "waiting_for_keychain"
        /// Everything is at the destination.
        case done
        /// Stopped. `retry` sets it back to `queued`.
        case failed
    }

    /// The session folder name.
    public var id: String { sessionId + "|" + destination.rawValue }
    public var sessionId: String
    public var folderPath: String
    public var destination: SyncDestination
    public var state: State
    public var enqueuedAt: UTCStamp
    public var updatedAt: UTCStamp
    /// Failed attempts in a row. A success sets it to 0.
    public var attempts: Int
    public var retryAt: UTCStamp?
    public var lastError: SyncFailure?
    /// A link to the folder at the destination.
    public var link: String?
    /// Remote ids of folders, keyed by path inside the session (`""` is the session folder).
    public var remoteFolders: [String: String]
    /// Files at the destination, keyed by path inside the session.
    public var files: [String: SyncedFile]
    public var inFlight: InFlightUpload?

    public init(sessionId: String, folderPath: String, destination: SyncDestination, now: UTCStamp) {
        self.sessionId = sessionId
        self.folderPath = folderPath
        self.destination = destination
        self.state = .queued
        self.enqueuedAt = now
        self.updatedAt = now
        self.attempts = 0
        self.remoteFolders = [:]
        self.files = [:]
    }

    /// The files of a plan that the destination does not have yet, in upload order.
    public func pending(in plan: [SyncPlan.Item]) -> [SyncPlan.Item] {
        plan.filter { files[$0.path]?.fingerprint != $0.fingerprint }
    }

    /// The share of bytes of a plan that the destination has, from 0 to 1.
    public func progress(in plan: [SyncPlan.Item]) -> Double {
        let total = plan.reduce(Int64(0)) { $0 + max($1.fingerprint.size, 1) }
        guard total > 0 else { return 1 }
        var done: Int64 = 0
        for item in plan {
            if files[item.path]?.fingerprint == item.fingerprint {
                done += max(item.fingerprint.size, 1)
            } else if let f = inFlight, f.path == item.path, f.fingerprint == item.fingerprint {
                done += f.confirmedBytes
            }
        }
        return min(1, Double(done) / Double(total))
    }
}

/// The persistent sync queue: a pure state machine.
///
/// The queue does no I/O and reads no clock. The caller passes `now`, runs
/// the job that `next` returns, and reports the result. `SyncQueueStore`
/// saves it after each change, so it survives quit, sleep and network loss.
public struct SyncQueue: Codable, Equatable, Sendable {
    public struct Backoff: Codable, Equatable, Sendable {
        public var baseMs: Int64
        public var maxMs: Int64
        /// Transient failures in a row before the job stops as `failed`.
        public var maxAttempts: Int

        public init(baseMs: Int64 = 5_000, maxMs: Int64 = 15 * 60_000, maxAttempts: Int = 12) {
            self.baseMs = baseMs
            self.maxMs = maxMs
            self.maxAttempts = maxAttempts
        }

        /// 5 s, 10 s, 20 s ... up to 15 min.
        public func delayMs(afterAttempt attempt: Int) -> Int64 {
            let shift = min(max(attempt - 1, 0), 30)
            let delay = baseMs.multipliedReportingOverflow(by: Int64(1) << Int64(shift))
            return delay.overflow ? maxMs : min(delay.partialValue, maxMs)
        }
    }

    public var schemaVersion = 1
    public var jobs: [SyncJob] = []
    public var backoff = Backoff()

    public init(jobs: [SyncJob] = [], backoff: Backoff = Backoff()) {
        self.jobs = jobs
        self.backoff = backoff
    }

    public func job(_ id: String) -> SyncJob? { jobs.first { $0.id == id } }

    private mutating func update(_ id: String, now: UTCStamp, _ change: (inout SyncJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
        jobs[i].updatedAt = now
    }

    // MARK: Inputs

    /// Adds a session, or wakes it again when it is already in the queue (for
    /// example after the transcript was added). Returns the job id.
    @discardableResult
    public mutating func enqueue(folder: URL, destination: SyncDestination, now: UTCStamp) -> String {
        let sessionId = folder.standardizedFileURL.lastPathComponent
        let id = sessionId + "|" + destination.rawValue
        if jobs.contains(where: { $0.id == id }) {
            update(id, now: now) { job in
                job.folderPath = folder.standardizedFileURL.path
                if job.state != .running {
                    job.state = .queued
                    job.attempts = 0
                    job.retryAt = nil
                    job.lastError = nil
                }
            }
        } else {
            jobs.append(SyncJob(sessionId: sessionId, folderPath: folder.standardizedFileURL.path,
                                destination: destination, now: now))
        }
        return id
    }

    /// The next job to run, oldest first. Nil when nothing is due.
    public func next(now: UTCStamp) -> SyncJob? {
        jobs.filter { job in
            switch job.state {
            case .queued: return true
            case .retrying: return (job.retryAt ?? now) <= now
            default: return false
            }
        }.min { $0.enqueuedAt < $1.enqueuedAt }
    }

    /// When the caller must call `next` again. Nil when no job waits for a time.
    public func nextWake(now: UTCStamp) -> UTCStamp? {
        if jobs.contains(where: { $0.state == .queued }) { return now }
        return jobs.compactMap { $0.state == .retrying ? $0.retryAt : nil }.min()
    }

    public mutating func started(_ id: String, now: UTCStamp) {
        update(id, now: now) { $0.state = .running }
    }

    /// Records one file at the destination. The worker calls it after each file.
    public mutating func fileSynced(_ id: String, path: String, file: SyncedFile, now: UTCStamp) {
        update(id, now: now) { job in
            job.files[path] = file
            if job.inFlight?.path == path { job.inFlight = nil }
            // Progress counts as success: the backoff starts again.
            job.attempts = 0
        }
    }

    public mutating func folderCreated(_ id: String, path: String, remoteId: String, now: UTCStamp) {
        update(id, now: now) { $0.remoteFolders[path] = remoteId }
    }

    public mutating func uploadProgressed(_ id: String, upload: InFlightUpload?, now: UTCStamp) {
        update(id, now: now) { $0.inFlight = upload }
    }

    public mutating func succeeded(_ id: String, link: String?, now: UTCStamp) {
        update(id, now: now) { job in
            job.state = .done
            job.attempts = 0
            job.retryAt = nil
            job.lastError = nil
            job.inFlight = nil
            if let link { job.link = link }
        }
    }

    public mutating func failed(_ id: String, _ failure: SyncFailure, now: UTCStamp) {
        let backoff = self.backoff
        update(id, now: now) { job in
            job.lastError = failure
            job.retryAt = nil
            switch failure.kind {
            case .offline:
                job.state = .waitingForNetwork
            case .auth:
                job.state = .waitingForSignIn
            case .keychain:
                job.state = .waitingForKeychain
            case .permanent:
                job.state = .failed
            case .transient:
                job.attempts += 1
                if job.attempts >= backoff.maxAttempts {
                    job.state = .failed
                } else {
                    job.state = .retrying
                    job.retryAt = now.advanced(byMilliseconds: backoff.delayMs(afterAttempt: job.attempts))
                }
            }
        }
    }

    /// The network is back: jobs that waited for it run now.
    public mutating func networkAvailable(now: UTCStamp) {
        wake(where: { $0.state == .waitingForNetwork || $0.state == .retrying }, now: now)
    }

    /// The person signed in: jobs that waited for it run now.
    public mutating func signedIn(now: UTCStamp) {
        wake(where: { $0.state == .waitingForSignIn }, now: now)
    }

    /// The person allowed Keychain access: jobs that waited for it run now.
    public mutating func keychainUnlocked(now: UTCStamp) {
        wake(where: { $0.state == .waitingForKeychain }, now: now)
    }

    /// The Mac woke from sleep: waiting jobs try again.
    public mutating func didWake(now: UTCStamp) {
        networkAvailable(now: now)
    }

    /// Runs failed jobs again, or one job when `id` is given.
    public mutating func retry(_ id: String? = nil, now: UTCStamp) {
        wake(where: { ($0.state == .failed || $0.state == .retrying || $0.state == .waitingForNetwork)
                      && (id == nil || $0.id == id) }, now: now)
    }

    /// A job that was `running` when the app quit did not finish. Run it again.
    public mutating func recoverAfterLaunch(now: UTCStamp) {
        wake(where: { $0.state == .running }, now: now)
    }

    public mutating func remove(_ id: String) {
        jobs.removeAll { $0.id == id }
    }

    /// Removes finished jobs older than `age`.
    public mutating func prune(doneBefore cutoff: UTCStamp) {
        jobs.removeAll { $0.state == .done && $0.updatedAt < cutoff }
    }

    private mutating func wake(where predicate: (SyncJob) -> Bool, now: UTCStamp) {
        for i in jobs.indices where predicate(jobs[i]) {
            jobs[i].state = .queued
            jobs[i].retryAt = nil
            jobs[i].attempts = 0
            jobs[i].updatedAt = now
        }
    }
}

/// Saves the queue as JSON. Each save is atomic.
public struct SyncQueueStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() throws -> SyncQueue {
        guard FileManager.default.fileExists(atPath: url.path) else { return SyncQueue() }
        return try AnnotateJSON.decoder().decode(SyncQueue.self, from: Data(contentsOf: url))
    }

    public func save(_ queue: SyncQueue) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AnnotateJSON.encoder().encode(queue).write(to: url, options: .atomic)
    }

    /// Loads, changes and saves the queue in one step.
    @discardableResult
    public func update<T>(_ change: (inout SyncQueue) throws -> T) throws -> T {
        var queue = try load()
        let result = try change(&queue)
        try save(queue)
        return result
    }
}
