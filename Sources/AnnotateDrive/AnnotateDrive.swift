import AnnotateCore
import Foundation

/// Google Drive sync.
///
/// Two destinations produce the same folder, `Annotate/<session id>/...`:
/// - `google`: Google sign-in in the browser (loopback redirect, PKCE),
///   scope `drive.file`, resumable uploads. See `GoogleAuth` and `DriveClient`.
/// - `drive_folder`: a copy into the Google Drive for desktop folder. See
///   `DriveFolderRunner`.
///
/// `SyncEngine` runs the persistent `SyncQueue` from AnnotateCore.
public enum AnnotateDrive {
    public static let isImplemented = true

    /// The folder in Drive that holds all sessions.
    public static let rootFolderName = "Annotate"

    /// `~/Library/Application Support/Annotate`, or `ANNOTATE_SUPPORT_DIR` when set.
    public static func supportDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let dir = environment["ANNOTATE_SUPPORT_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Annotate", isDirectory: true)
    }

    public static func queueStore(environment: [String: String] = ProcessInfo.processInfo.environment) -> SyncQueueStore {
        SyncQueueStore(url: supportDirectory(environment: environment).appendingPathComponent("sync-queue.json"))
    }
}

/// Google client settings. Saved in `drive.json` in the support directory.
///
/// The destination itself is `AnnotateSettings.syncMode`.
///
/// No OAuth client is in the repository. The person creates a Desktop app
/// client in Google Cloud and gives its id with `annotate sync config`, or in
/// the environment as `ANNOTATE_GOOGLE_CLIENT_ID` and `ANNOTATE_GOOGLE_CLIENT_SECRET`.
public struct DriveSettings: Codable, Equatable, Sendable {
    public var clientId: String?
    /// Google issues a secret for Desktop clients and its token endpoint asks
    /// for it. It is not confidential in a desktop app; PKCE protects the flow.
    public var clientSecret: String?
    /// Drive-folder mode: the synced folder that holds the sessions. Nil means
    /// `<My Drive>/Annotate`. It can be a folder that a teammate shared.
    public var syncFolderPath: String?
    /// Google mode: the id of the `Annotate` folder that Annotate created in
    /// Drive. Annotate reuses it, so the person shares it one time.
    public var rootFolderId: String?

    public init(clientId: String? = nil, clientSecret: String? = nil, syncFolderPath: String? = nil,
                rootFolderId: String? = nil) {
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.syncFolderPath = syncFolderPath
        self.rootFolderId = rootFolderId
    }

    public var syncFolderURL: URL? {
        guard let syncFolderPath, !syncFolderPath.isEmpty else { return nil }
        return URL(fileURLWithPath: (syncFolderPath as NSString).expandingTildeInPath, isDirectory: true)
    }

    public static func url(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        AnnotateDrive.supportDirectory(environment: environment).appendingPathComponent("drive.json")
    }

    /// The saved settings, with the environment on top.
    public static func load(environment: [String: String] = ProcessInfo.processInfo.environment,
                            applyEnvironment: Bool = true) -> DriveSettings {
        let file = url(environment: environment)
        // Older builds wrote this file with mode 644. It holds the client secret: fix it on read.
        if let mode = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber,
           mode.intValue & 0o077 != 0 {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        var settings = (try? AnnotateJSON.decoder().decode(DriveSettings.self, from: Data(contentsOf: file)))
            ?? DriveSettings()
        guard applyEnvironment else { return settings }
        // A release build can carry the client in its Info.plist, so a teammate needs no setup.
        if settings.clientId == nil, let id = Bundle.main.object(forInfoDictionaryKey: "AnnotateGoogleClientID") as? String,
           !id.isEmpty {
            settings.clientId = id
            settings.clientSecret = settings.clientSecret
                ?? Bundle.main.object(forInfoDictionaryKey: "AnnotateGoogleClientSecret") as? String
        }
        if let id = environment["ANNOTATE_GOOGLE_CLIENT_ID"], !id.isEmpty { settings.clientId = id }
        if let secret = environment["ANNOTATE_GOOGLE_CLIENT_SECRET"], !secret.isEmpty { settings.clientSecret = secret }
        return settings
    }

    public func save(environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        let url = Self.url(environment: environment)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AnnotateJSON.encoder().encode(self).write(to: url, options: .atomic)
        // The file holds the client secret: owner read and write only.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public var oauthClient: OAuthClient? {
        guard let clientId, !clientId.isEmpty else { return nil }
        return OAuthClient(id: clientId, secret: clientSecret)
    }
}

/// The `Annotate` folder in Drive, created once and then reused by its id.
///
/// With the `drive.file` scope, Annotate can write only into folders that it
/// created. So the root is always a folder that Annotate made. The person
/// shares that folder with teammates (`annotate sync share EMAIL`).
public actor DriveRootFolder {
    private let load: @Sendable () -> String?
    private let save: @Sendable (String) -> Void
    private var cached: String?

    public init(load: @escaping @Sendable () -> String?, save: @escaping @Sendable (String) -> Void) {
        self.load = load
        self.save = save
    }

    /// Keeps the id in memory only. For tests.
    public static func inMemory(_ id: String? = nil) -> DriveRootFolder {
        let box = IdBox(id)
        return DriveRootFolder(load: { box.value }, save: { box.value = $0 })
    }

    /// Keeps the id in `drive.json`.
    public static func settingsFile(environment: [String: String] = ProcessInfo.processInfo.environment) -> DriveRootFolder {
        DriveRootFolder(
            load: { DriveSettings.load(environment: environment, applyEnvironment: false).rootFolderId },
            save: { id in
                var s = DriveSettings.load(environment: environment, applyEnvironment: false)
                s.rootFolderId = id
                try? s.save(environment: environment)
            })
    }

    /// The id of the root folder. Checks a stored id once per run, and makes a
    /// new folder when the old one is gone or in the trash.
    public func id(client: DriveClient) async throws -> String {
        if let cached { return cached }
        if let stored = load(), let file = try await client.file(id: stored), file.trashed != true {
            cached = stored
            return stored
        }
        let folder = try await client.findOrCreateFolder(named: AnnotateDrive.rootFolderName, in: "root")
        save(folder.id)
        cached = folder.id
        return folder.id
    }

    final class IdBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: String?
        init(_ value: String?) { stored = value }
        var value: String? {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
    }
}
