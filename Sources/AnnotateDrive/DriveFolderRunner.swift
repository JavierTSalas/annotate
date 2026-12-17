import AnnotateCore
import Foundation

/// Copies a session folder into a folder that Google Drive for desktop syncs.
///
/// The default is `<My Drive>/Annotate`. The person can choose any other
/// synced folder, for example a folder that a teammate shared and that is
/// added to My Drive, or a folder in a shared drive.
///
/// Google's app then uploads it. This mode needs no OAuth client and no
/// sign-in in Annotate. Each file is copied to a hidden temporary name and
/// then renamed, so Drive never uploads half a file.
public struct DriveFolderRunner: SyncJobRunning {
    /// The folder that holds the sessions. Nil means `<My Drive>/Annotate`, found when the job runs.
    public let folder: URL?
    /// The home folder to search. Tests pass a temporary one.
    public let home: URL

    public init(folder: URL? = nil, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.folder = folder
        self.home = home
    }

    /// The folder that holds the sessions: the chosen one, or `<My Drive>/Annotate`.
    public static func sessionsFolder(chosen: URL?, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        chosen ?? locate(home: home)?.appendingPathComponent(AnnotateDrive.rootFolderName, isDirectory: true)
    }

    /// Finds `~/Library/CloudStorage/GoogleDrive-<account>/My Drive`.
    ///
    /// With several accounts, the first in name order wins; set
    /// `drive_folder_path` to choose. Older versions of the app used
    /// `/Volumes/GoogleDrive/My Drive`.
    public static func locate(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let fm = FileManager.default
        let cloud = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
        let accounts = ((try? fm.contentsOfDirectory(atPath: cloud.path)) ?? [])
            .filter { $0.hasPrefix("GoogleDrive-") }.sorted()
        for account in accounts {
            let base = cloud.appendingPathComponent(account, isDirectory: true)
            let myDrive = base.appendingPathComponent("My Drive", isDirectory: true)
            if fm.fileExists(atPath: myDrive.path) { return myDrive }
            // Other languages name "My Drive" differently. Take the one folder that is not a shared drive.
            let children = ((try? fm.contentsOfDirectory(atPath: base.path)) ?? [])
                .filter { !$0.hasPrefix(".") && $0 != "Shared drives" && $0 != "Other computers" }
            if children.count == 1 { return base.appendingPathComponent(children[0], isDirectory: true) }
        }
        let legacy = URL(fileURLWithPath: "/Volumes/GoogleDrive/My Drive", isDirectory: true)
        return fm.fileExists(atPath: legacy.path) ? legacy : nil
    }

    public func run(job: SyncJob, plan: [SyncPlan.Item], recorder: SyncRecorder,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> String? {
        guard let container = Self.sessionsFolder(chosen: folder, home: home) else {
            throw SyncFailure(.permanent,
                              "Google Drive for desktop is not installed or not signed in. Install it, choose a folder with: annotate sync config --folder PATH, or use: annotate sync config --mode google")
        }
        let fm = FileManager.default
        let source = URL(fileURLWithPath: job.folderPath, isDirectory: true)
        let target = container.appendingPathComponent(job.sessionId, isDirectory: true)
        var job = job
        for item in job.pending(in: plan) {
            try Task.checkCancellation()
            let from = source.appendingPathComponent(item.path)
            let to = target.appendingPathComponent(item.path)
            do {
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                let partial = to.deletingLastPathComponent().appendingPathComponent(".\(to.lastPathComponent).annotate-partial")
                try? fm.removeItem(at: partial)
                try fm.copyItem(at: from, to: partial)
                if fm.fileExists(atPath: to.path) {
                    _ = try fm.replaceItemAt(to, withItemAt: partial)
                } else {
                    try fm.moveItem(at: partial, to: to)
                }
            } catch {
                let nsError = error as NSError
                let full = nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError
                throw SyncFailure(full ? .permanent : .transient, "Cannot copy \(item.path): \(error.localizedDescription)")
            }
            let synced = SyncedFile(fingerprint: item.fingerprint, remoteId: nil)
            job.files[item.path] = synced
            try recorder.fileSynced(item.path, synced)
            progress(job.progress(in: plan))
        }
        return target.absoluteString
    }
}
