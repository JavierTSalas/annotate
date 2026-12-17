import AnnotateCore
import ArgumentParser
import Foundation
#if os(macOS)
import AnnotateDrive
#endif

/// The sync commands. They need Apple frameworks, so they exist only on macOS.
enum DriveCommands {
    static var all: [any ParsableCommand.Type] {
        #if os(macOS)
        return [Sync.self]
        #else
        return []
        #endif
    }
}

#if os(macOS)
/// One status line on standard error, so standard output stays clean for --json.
private func say(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

private func parseDestination(_ text: String) throws -> SyncDestination {
    switch text.lowercased().replacingOccurrences(of: "-", with: "_") {
    case "google", "google_sign_in": return .google
    case "drive_folder", "folder": return .driveFolder
    default: throw ValidationError("Destination must be google or drive-folder, not \(text)")
    }
}

/// Opens the Google consent page in the default browser.
@Sendable private func openInBrowser(_ url: URL) {
    say("Opening the browser to sign in. If it does not open, visit:\n\(url.absoluteString)")
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = [url.absoluteString]
    try? open.run()
}

/// The objects that every sync command needs.
struct SyncContext {
    let settings: AnnotateSettings
    let drive: DriveSettings
    let auth: GoogleAuth
    let engine: SyncEngine

    init() throws {
        settings = try AnnotateSettings.load()
        drive = DriveSettings.load()
        auth = GoogleAuth(client: drive.oauthClient, store: TokenStores.standard())
        engine = SyncEngine(store: AnnotateDrive.queueStore(), runners: [
            .google: GoogleDriveRunner(client: DriveClient(auth: auth), root: .settingsFile()),
            .driveFolder: DriveFolderRunner(folder: drive.syncFolderURL),
        ])
    }

    func destination(_ option: String?) throws -> SyncDestination {
        if let option { return try parseDestination(option) }
        guard let d = SyncDestination(settings.syncMode) else {
            throw ValidationError("Sync is off. Run: annotate sync config --mode google (or drive-folder), or pass --destination.")
        }
        return d
    }
}

struct Sync: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Sync sessions to Google Drive, and pull sessions that a teammate shared.",
        discussion: """
        Two modes give the same folder, My Drive/Annotate/<session id>/:
          google        Google sign-in, scope drive.file, resumable upload. Needs an OAuth client.
          drive-folder  Copy into the Google Drive for desktop folder. No sign-in in Annotate.

        Setup for google:
          annotate sync config --mode google --client-id ID --client-secret SECRET
          annotate sync login
        Daily use:
          annotate sync now SESSION     upload one session, then the rest of the queue
          annotate sync status
        Share with a teammate:
          annotate sync share buddy@example.com
          (teammate) annotate sync pull
        See docs/drive-sync.md.
        """,
        subcommands: [Config.self, Login.self, Logout.self, Status.self, Now.self, Retry.self, Share.self, Pull.self, Open.self]
    )

    struct Config: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show or change the sync settings.")
        @Option(help: "off, google or drive-folder.") var mode: String?
        @Option(help: "OAuth client id of a Desktop app client.") var clientId: String?
        @Option(help: "OAuth client secret of that client.") var clientSecret: String?
        @Option(help: "Drive-folder mode: the synced folder for sessions, for example a shared one. Default: <My Drive>/Annotate.")
        var folder: String?
        @Flag(help: "Print JSON.") var json = false

        func run() async throws {
            var settings = try AnnotateSettings.load()
            var drive = DriveSettings.load(applyEnvironment: false)
            if let mode {
                switch mode.lowercased() {
                case "off": settings.syncMode = .off
                default: settings.syncMode = try parseDestination(mode).mode
                }
                try settings.save()
            }
            if let clientId { drive.clientId = clientId.isEmpty ? nil : clientId }
            if let clientSecret { drive.clientSecret = clientSecret.isEmpty ? nil : clientSecret }
            if let folder { drive.syncFolderPath = folder.isEmpty ? nil : folderURL(folder).path }
            if clientId != nil || clientSecret != nil || folder != nil { try drive.save() }

            struct Out: Encodable {
                var mode: String, clientId: String?, hasClientSecret: Bool, syncFolder: String?,
                    driveRootFolderId: String?, settingsFile: String
            }
            let effective = DriveSettings.load()
            let out = Out(mode: settings.syncMode.rawValue, clientId: effective.clientId,
                          hasClientSecret: effective.clientSecret != nil,
                          syncFolder: DriveFolderRunner.sessionsFolder(chosen: effective.syncFolderURL)?.path,
                          driveRootFolderId: effective.rootFolderId, settingsFile: DriveSettings.url().path)
            if json { return try printJSON(out) }
            print("Mode:          \(out.mode)")
            print("Client id:     \(out.clientId ?? "not set")")
            print("Client secret: \(out.hasClientSecret ? "set" : "not set")")
            print("Sync folder:   \(out.syncFolder ?? "not found") (drive-folder mode)")
            print("Drive folder:  \(out.driveRootFolderId.map(DriveClient.folderLink(id:)) ?? "not created yet") (google mode)")
        }
    }

    struct Login: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Sign in to Google in the browser. Annotate asks only for the files it creates (drive.file).")
        @Option(help: "Seconds to wait for the browser.") var timeout: Double = 300

        func run() async throws {
            let context = try SyncContext()
            let tokens = try await context.auth.signIn(open: openInBrowser, timeoutSeconds: timeout)
            try await context.engine.signedIn()
            print("Signed in\(tokens.email.map { " as \($0)" } ?? ""). Sessions sync to My Drive/Annotate.")
        }
    }

    struct Logout: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Sign out, revoke the grant and delete the tokens.")
        func run() async throws {
            try await SyncContext().auth.signOut()
            print("Signed out.")
        }
    }

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show the sign-in and the sync queue.")
        @Flag(help: "Print JSON.") var json = false

        struct Out: Encodable {
            struct Job: Encodable {
                var id: String, session: String, destination: String, state: String, files: Int
                var retryAt: UTCStamp?, error: String?, link: String?, uploadingBytes: Int64?
            }
            var mode: String, signedIn: Bool, account: String?, clientConfigured: Bool, driveFolder: String?
            var jobs: [Job]
        }

        func run() async throws {
            let context = try SyncContext()
            let tokens = try? await context.auth.tokens()
            let queue = try await context.engine.queue()
            let out = Out(
                mode: context.settings.syncMode.rawValue, signedIn: tokens != nil, account: tokens?.email,
                clientConfigured: context.drive.oauthClient != nil,
                driveFolder: DriveFolderRunner.sessionsFolder(chosen: context.drive.syncFolderURL)?.path,
                jobs: queue.jobs.map {
                    .init(id: $0.id, session: $0.sessionId, destination: $0.destination.rawValue, state: $0.state.rawValue,
                          files: $0.files.count, retryAt: $0.retryAt, error: $0.lastError?.description, link: $0.link,
                          uploadingBytes: $0.inFlight?.confirmedBytes)
                })
            if json { return try printJSON(out) }
            print("Mode:      \(out.mode)")
            print("Google:    \(out.signedIn ? "signed in\(out.account.map { " as \($0)" } ?? "")" : "not signed in")\(out.clientConfigured ? "" : " (no client id)")")
            print("Drive app: \(out.driveFolder ?? "not found")")
            if out.jobs.isEmpty { print("Queue:     empty") }
            for job in out.jobs {
                var line = "\(job.state.padding(toLength: 20, withPad: " ", startingAt: 0)) \(job.session) -> \(job.destination), \(job.files) files"
                if let retry = job.retryAt { line += ", retry at \(retry)" }
                if let error = job.error { line += "\n    \(error)" }
                if let link = job.link, job.state == "done" { line += "\n    \(link)" }
                print(line)
            }
        }
    }

    struct Now: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Sync a session now, then every other job that is due.",
            discussion: "Without SESSION, runs the queue. Exit code 1 when a job does not finish.")
        @Argument(help: "A session folder to add to the queue.") var session: String?
        @Option(help: "google or drive-folder. Default: the sync mode in the settings.") var destination: String?
        @Flag(help: "Print JSON.") var json = false

        func run() async throws {
            let context = try SyncContext()
            try await context.engine.recoverAfterLaunch()
            try await context.engine.networkAvailable()
            if let session {
                let folder = folderURL(session)
                guard (try? SessionStore.load(folder: folder)) != nil else {
                    throw ValidationError("Not a session folder: \(folder.path)")
                }
                try await context.engine.enqueue(folder: folder, destination: try context.destination(destination))
            }
            let quiet = json
            let jobs = try await context.engine.drain { id, fraction in
                if !quiet { say("\(id.split(separator: "|").first ?? ""): \(Int(fraction * 100))%") }
            }
            if json {
                struct Out: Encodable { var id: String, state: String, link: String?, error: String? }
                try printJSON(jobs.map { Out(id: $0.id, state: $0.state.rawValue, link: $0.link,
                                             error: $0.lastError?.description) })
            } else {
                if jobs.isEmpty { print("Nothing to sync.") }
                for job in jobs {
                    switch job.state {
                    case .done: print("Synced \(job.sessionId)\(job.link.map { ": \($0)" } ?? "")")
                    default: print("\(job.state.rawValue): \(job.sessionId): \(job.lastError?.description ?? "")")
                    }
                }
            }
            if jobs.contains(where: { $0.state != .done }) { throw ExitCode(1) }
        }
    }

    struct Retry: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Queue failed or waiting jobs again. Then run: annotate sync now")
        @Argument(help: "A job id from status. Default: all.") var job: String?
        func run() async throws {
            try await SyncContext().engine.retry(job)
            print("Queued again.")
        }
    }

    struct Share: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Share your Annotate folder in Drive with a teammate.",
            discussion: """
            Google mode only. The teammate then adds the folder to their My Drive \
            ("Add shortcut to Drive") and runs: annotate sync pull
            """)
        @Argument(help: "The teammate's Google account.") var email: String
        @Option(help: "reader, commenter or writer.") var role: String = "reader"
        @Flag(help: "Do not send Google's notification email.") var noEmail = false

        func run() async throws {
            guard let shareRole = DriveClient.ShareRole(rawValue: role) else {
                throw ValidationError("Role must be reader, commenter or writer.")
            }
            let context = try SyncContext()
            let client = DriveClient(auth: context.auth)
            let id = try await DriveRootFolder.settingsFile().id(client: client)
            try await client.share(id: id, email: email, role: shareRole, notify: !noEmail)
            print("Shared My Drive/\(AnnotateDrive.rootFolderName) with \(email) as \(role).")
            print(DriveClient.folderLink(id: id))
        }
    }

    struct Pull: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Copy sessions that a teammate shared into your sessions folder.",
            discussion: """
            Default: through the Drive API, from every Annotate folder shared with \
            your Google account (run annotate sync login once). Text comes first, \
            then screenshots, then recordings. Only new and changed files download. \
            With --no-recordings, recordings stay in Drive: open them with \
            annotate sync open SESSION. It never deletes and never writes to Drive.

            --via drive-folder reads the shared folder through Google Drive for \
            desktop instead (add it to My Drive first).
            """)
        @Option(name: .customLong("folder-id"), help: "Pull this Drive folder id. Repeat for more. Default: all shared Annotate folders.")
        var folderIds: [String] = []
        @Flag(help: "Leave recordings in Drive and keep a link to stream them.") var noRecordings = false
        @Option(help: "api or drive-folder. Default: api when signed in.") var via: String?
        @Option(help: "With --via drive-folder: the shared folder on this Mac. Default: <My Drive>/Annotate.") var from: String?
        @Option(help: "Where to copy. Default: the sessions folder in the settings.") var to: String?
        @Flag(help: "Print JSON.") var json = false

        func run() async throws {
            let context = try SyncContext()
            let destination = to.map(folderURL) ?? context.settings.sessionsRootURL
            let quiet = json
            let signedIn = (try? await context.auth.tokens()) != nil
            let useFolder: Bool
            switch via?.lowercased().replacingOccurrences(of: "_", with: "-") {
            case nil: useFolder = !signedIn && from != nil
            case "api", "google": useFolder = false
            case "drive-folder", "folder": useFolder = true
            default: throw ValidationError("--via must be api or drive-folder.")
            }

            if useFolder {
                guard let source = from.map(folderURL) ?? SessionPuller.defaultSource() else {
                    throw ValidationError("Google Drive for desktop is not found. Install it, or pass --from PATH.")
                }
                let result = try SessionPuller(source: source, destination: destination).pull { file in
                    if !quiet { say("Copying \(file)") }
                }
                if json { return try printJSON(result) }
                print("\(result.copied.count) new, \(result.updated.count) updated, \(result.unchanged.count) unchanged, \(result.skipped.count) not complete")
                for name in result.copied + result.updated { print(destination.appendingPathComponent(name).path) }
                return
            }

            // One-time setup for a teammate: the first pull signs in and asks
            // for read access. The person who records never grants it.
            let tokens = try? await context.auth.tokens()
            if tokens == nil || (tokens?.scope != nil && tokens?.canReadShared == false) {
                say("Annotate needs read access to the sessions shared with you. Sign in once in the browser.")
                _ = try await context.auth.signIn(open: openInBrowser, includeRead: true)
                try await context.engine.signedIn()
            }
            let puller = GoogleSessionPuller(client: DriveClient(auth: context.auth), destination: destination,
                                             includeRecordings: !noRecordings)
            let result = try await puller.pull(folderIds: folderIds.isEmpty ? nil : folderIds) { file in
                if !quiet { say("Downloading \(file)") }
            }
            if json { return try printJSON(result) }
            print("\(result.copied.count) new, \(result.updated.count) updated, \(result.unchanged.count) unchanged, \(result.skipped.count) not complete, \(result.downloadedFiles) files downloaded")
            for name in result.copied + result.updated { print(destination.appendingPathComponent(name).path) }
            for stream in result.streamOnly { print("Stream \(stream.session)/\(stream.path): \(stream.link)") }
        }
    }

    struct Open: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Open the recording of a session: the local file, or the Drive link that streams it.")
        @Argument(help: "The session folder.") var session: String
        @Flag(name: .customLong("print"), help: "Print the path or link instead of opening it.") var printOnly = false

        func run() async throws {
            let folder = folderURL(session)
            let manifest = try SessionStore.load(folder: folder)
            let links = GoogleSessionPuller.streamLinks(session: folder)
            var target: String?
            for recording in manifest.recordings {
                let local = folder.appendingPathComponent(recording.file)
                if let size = try? FileFingerprint(of: local).size, size > 0 {
                    target = local.path
                    break
                }
                if let link = links[recording.file] {
                    target = link
                    break
                }
            }
            guard let target else { throw ValidationError("No recording in \(folder.path), and no Drive link.") }
            if printOnly { return print(target) }
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = [target]
            try open.run()
            open.waitUntilExit()
            print(target)
        }
    }
}
#endif
