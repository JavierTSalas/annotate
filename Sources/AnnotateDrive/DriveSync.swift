import AnnotateCore
import Foundation

/// Everything that sync needs, built from the saved settings: the app and the
/// CLI share it. Keep one per process, so one engine owns the queue file.
public struct DriveSync: Sendable {
    public let settings: AnnotateSettings
    public let drive: DriveSettings
    public let auth: GoogleAuth
    public let engine: SyncEngine

    public init(settings: AnnotateSettings, drive: DriveSettings = .load(),
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.settings = settings
        self.drive = drive
        auth = GoogleAuth(client: drive.oauthClient, store: TokenStores.standard(environment: environment))
        engine = SyncEngine(store: AnnotateDrive.queueStore(environment: environment), runners: [
            .google: GoogleDriveRunner(client: DriveClient(auth: auth), root: .settingsFile(environment: environment)),
            .driveFolder: DriveFolderRunner(folder: drive.syncFolderURL),
        ])
    }

    /// Parts given directly, for tests and for an app that builds its own engine.
    public init(settings: AnnotateSettings, drive: DriveSettings, auth: GoogleAuth, engine: SyncEngine) {
        self.settings = settings
        self.drive = drive
        self.auth = auth
        self.engine = engine
    }

    /// The destination of the configured sync mode. Nil when sync is off.
    public var destination: SyncDestination? { SyncDestination(settings.syncMode) }

    /// The seam that the app calls after a session ends. Nil when sync is off.
    public var sessionSync: QueuedSessionSync? {
        destination.map { QueuedSessionSync(engine: engine, destination: $0) }
    }
}

extension AnnotateDrive {
    /// The sync for the configured destination, or nil when sync is off.
    /// Builds a new engine each call: an app that syncs many sessions should
    /// keep one `DriveSync` and use its `sessionSync`.
    public static func sessionSync(settings: AnnotateSettings, drive: DriveSettings = .load()) -> (any SessionSyncing)? {
        DriveSync(settings: settings, drive: drive).sessionSync
    }
}
