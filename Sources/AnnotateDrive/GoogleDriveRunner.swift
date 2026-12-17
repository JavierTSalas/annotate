import AnnotateCore
import Foundation

/// Uploads a session folder to `My Drive/Annotate/<session id>/` through the Drive API.
///
/// - Files go up in `SyncPlan` order: text, screenshots, recording.
/// - Each file uses a resumable upload. After a network loss, the runner asks
///   Drive how many bytes arrived and goes on from there.
/// - The upload session URL is saved in the queue, so a quit or a sleep in
///   the middle of a 1 GB recording also resumes.
/// - A file that changed (for example `SESSION.md` after transcription)
///   replaces its earlier version in Drive.
public struct GoogleDriveRunner: SyncJobRunning {
    public let client: DriveClient
    /// The `Annotate` folder in Drive.
    public let root: DriveRootFolder
    /// Bytes per request. Must be a multiple of 256 KiB.
    public let chunkSize: Int
    /// Tries per chunk before the job fails with a transient error.
    public let maxChunkAttempts: Int
    public let sleep: @Sendable (_ milliseconds: UInt64) async -> Void
    public let clock: @Sendable () -> UTCStamp

    public init(client: DriveClient, root: DriveRootFolder = .inMemory(), chunkSize: Int = 8 * 1024 * 1024, maxChunkAttempts: Int = 6,
                sleep: @escaping @Sendable (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0 * 1_000_000) },
                clock: @escaping @Sendable () -> UTCStamp = { .now() }) {
        precondition(chunkSize > 0 && chunkSize % (256 * 1024) == 0, "chunkSize must be a multiple of 256 KiB")
        self.client = client
        self.root = root
        self.chunkSize = chunkSize
        self.maxChunkAttempts = maxChunkAttempts
        self.sleep = sleep
        self.clock = clock
    }

    /// Google keeps a resumable session for one week. Start again after six days.
    static let sessionLifetimeMs: Int64 = 6 * 24 * 3_600_000

    public func run(job: SyncJob, plan: [SyncPlan.Item], recorder: SyncRecorder,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> String? {
        var job = job
        // The person may have deleted the folder in Drive. Then upload everything again.
        if let id = job.remoteFolders[""] {
            let folder = try await client.file(id: id)
            if folder == nil || folder?.trashed == true {
                try recorder.resetRemote()
                job = try recorder.job() ?? job
            }
        }
        let sessionFolder = try await folderId(for: "", job: &job, recorder: recorder)
        let folder = URL(fileURLWithPath: job.folderPath, isDirectory: true)

        for item in job.pending(in: plan) {
            let dir = (item.path as NSString).deletingLastPathComponent
            let parent = dir.isEmpty ? sessionFolder : try await folderId(for: dir, job: &job, recorder: recorder)
            let fileId = try await upload(item, from: folder.appendingPathComponent(item.path), parent: parent,
                                          job: &job, recorder: recorder, plan: plan, progress: progress)
            let synced = SyncedFile(fingerprint: item.fingerprint, remoteId: fileId)
            job.files[item.path] = synced
            job.inFlight = nil
            try recorder.fileSynced(item.path, synced)
            progress(job.progress(in: plan))
        }
        return DriveClient.folderLink(id: sessionFolder)
    }

    /// The Drive id of a folder inside the session (`""` is the session folder). Creates it when needed.
    func folderId(for path: String, job: inout SyncJob, recorder: SyncRecorder) async throws -> String {
        if let id = job.remoteFolders[path] { return id }
        let parent: String
        let name: String
        if path.isEmpty {
            parent = try await root.id(client: client)
            name = job.sessionId
        } else {
            let up = (path as NSString).deletingLastPathComponent
            parent = try await folderId(for: up, job: &job, recorder: recorder)
            name = (path as NSString).lastPathComponent
        }
        let id = try await client.findOrCreateFolder(named: name, in: parent).id
        job.remoteFolders[path] = id
        try recorder.folderCreated(path, remoteId: id)
        return id
    }

    func upload(_ item: SyncPlan.Item, from url: URL, parent: String, job: inout SyncJob, recorder: SyncRecorder,
                plan: [SyncPlan.Item], progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let total = item.fingerprint.size
        let name = (item.path as NSString).lastPathComponent
        var existingId = job.files[item.path]?.remoteId
        let now = clock()

        // Resume the saved session when it belongs to this version of the file.
        var upload: InFlightUpload?
        if let saved = job.inFlight, saved.path == item.path, saved.fingerprint == item.fingerprint,
           now.milliseconds(since: saved.startedAt) < Self.sessionLifetimeMs {
            upload = saved
        }

        var restarts = 0
        while true {
            if upload == nil {
                let session: URL
                do {
                    session = try await client.startUpload(name: name, parent: parent, contentType: item.contentType,
                                                           size: total, existingId: existingId)
                } catch DriveClient.UploadError.fileGone {
                    existingId = nil
                    continue
                }
                upload = InFlightUpload(path: item.path, fingerprint: item.fingerprint,
                                        sessionUrl: session.absoluteString, startedAt: clock())
                job.inFlight = upload
                try recorder.inFlight(upload)
            }
            do {
                return try await send(url: url, total: total, upload: &upload!, job: &job, recorder: recorder,
                                      plan: plan, progress: progress)
            } catch DriveClient.UploadError.sessionGone {
                restarts += 1
                if restarts > 2 { throw DriveError(message: "Drive lost the upload of \(item.path) again", kind: .transient) }
                upload = nil
                job.inFlight = nil
                try recorder.inFlight(nil)
            }
        }
    }

    /// Sends the bytes of one file from the last confirmed offset.
    func send(url: URL, total: Int64, upload: inout InFlightUpload, job: inout SyncJob, recorder: SyncRecorder,
              plan: [SyncPlan.Item], progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        guard let session = URL(string: upload.sessionUrl) else { throw DriveClient.UploadError.sessionGone }
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw DriveError(message: "Cannot read \(url.path)", kind: .transient)
        }
        defer { try? handle.close() }

        var offset = upload.confirmedBytes
        var attempts = 0
        // After a resume the saved offset can be behind the server. Ask first.
        var mustAsk = offset > 0
        while true {
            do {
                let result: DriveClient.ChunkResult
                if mustAsk {
                    result = try await client.uploadStatus(session: session, total: total)
                    mustAsk = false
                } else {
                    try handle.seek(toOffset: UInt64(offset))
                    let count = Int(min(Int64(chunkSize), total - offset))
                    let data = count > 0 ? (try handle.read(upToCount: count) ?? Data()) : Data()
                    if Int64(data.count) != Int64(count) {
                        throw DriveError(message: "\(url.lastPathComponent) changed during the upload", kind: .transient)
                    }
                    result = try await client.uploadChunk(session: session, data: data, offset: offset, total: total)
                }
                switch result {
                case .complete(let fileId):
                    return fileId
                case .incomplete(let confirmed):
                    if confirmed > offset { attempts = 0 }
                    offset = confirmed
                    upload.confirmedBytes = confirmed
                    job.inFlight = upload
                    try recorder.inFlight(upload)
                    progress(job.progress(in: plan))
                }
            } catch let error as DriveClient.UploadError {
                throw error
            } catch {
                let driveError = DriveError.from(error)
                guard driveError.kind == .transient || driveError.kind == .offline else { throw driveError }
                attempts += 1
                if attempts >= maxChunkAttempts { throw driveError }
                // 1 s, 2 s, 4 s ... then ask Drive where to continue.
                await sleep(UInt64(1_000) << UInt64(min(attempts - 1, 5)))
                mustAsk = true
            }
        }
    }
}
