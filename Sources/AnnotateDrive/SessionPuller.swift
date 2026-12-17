import AnnotateCore
import Foundation

/// Copies sessions that a teammate shared from the Google Drive for desktop
/// folder into the local sessions folder.
///
/// The teammate shares their `Annotate` folder. You add it to My Drive
/// ("Add shortcut to Drive"), so Drive for desktop shows it on this Mac.
/// `pull` then copies each complete session that is new or changed. It never
/// deletes, and it never writes into the shared folder.
public struct SessionPuller: Sendable {
    public struct Result: Equatable, Sendable, Encodable {
        public var copied: [String] = []
        public var updated: [String] = []
        public var unchanged: [String] = []
        /// Folders that are not complete sessions yet (no `session.json`, or still uploading).
        public var skipped: [String] = []
    }

    public let source: URL
    public let destination: URL

    public init(source: URL, destination: URL) {
        self.source = source
        self.destination = destination
    }

    /// The chosen sync folder, or `<My Drive>/Annotate`. Nil when Drive for desktop is not found.
    public static func defaultSource(settings: DriveSettings = .load(),
                                     home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        DriveFolderRunner.sessionsFolder(chosen: settings.syncFolderURL, home: home)
    }

    /// A session is complete when `session.json` decodes and every recording it names exists.
    static func isComplete(_ folder: URL) -> Bool {
        guard let manifest = try? SessionStore.load(folder: folder) else { return false }
        return manifest.recordings.allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.file).path)
        }
    }

    public func pull(progress: @Sendable (String) -> Void = { _ in }) throws -> Result {
        let fm = FileManager.default
        var result = Result()
        let folders = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: [.skipsHiddenFiles])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for folder in folders {
            let name = folder.lastPathComponent
            guard Self.isComplete(folder) else {
                result.skipped.append(name)
                continue
            }
            let target = destination.appendingPathComponent(name, isDirectory: true)
            let existed = fm.fileExists(atPath: target.path)
            var changed = false
            for item in try SyncPlan.items(in: folder) {
                let to = target.appendingPathComponent(item.path)
                if let local = try? FileFingerprint(of: to), local.size == item.fingerprint.size,
                   local.modifiedMs >= item.fingerprint.modifiedMs {
                    continue
                }
                progress("\(name)/\(item.path)")
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                let partial = to.deletingLastPathComponent().appendingPathComponent(".\(to.lastPathComponent).annotate-partial")
                try? fm.removeItem(at: partial)
                try fm.copyItem(at: folder.appendingPathComponent(item.path), to: partial)
                if fm.fileExists(atPath: to.path) { _ = try fm.replaceItemAt(to, withItemAt: partial) } else { try fm.moveItem(at: partial, to: to) }
                changed = true
            }
            if !existed { result.copied.append(name) } else if changed { result.updated.append(name) } else { result.unchanged.append(name) }
        }
        return result
    }
}
