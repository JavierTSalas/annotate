#if os(macOS)
import AnnotateCore
import AnnotateDrive
import ArgumentParser
import Foundation

/// "0 KB", never "Zero KB", as in the app.
private func bytes(_ n: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    f.allowsNonnumericFormatting = false
    return f.string(fromByteCount: n)
}

private func storageManager(keepDays: Int?) throws -> StorageManager {
    var settings = try AnnotateSettings.load()
    if let keepDays { settings.storageKeepDays = keepDays }
    return StorageManager(settings: settings)
}

struct Storage: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Keep recent sessions on this Mac; move big files of old sessions to the sync destination.",
        discussion: """
        Sessions of the last 30 days stay whole. In older sessions, recordings and
        files of 20 MB or more can leave this Mac after the sync has verified them
        (Drive MD5 and size). They come back with `annotate storage fetch`.
        """,
        subcommands: [Status.self, Offload.self, Fetch.self]
    )

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show local, offloaded and reclaimable space per session.")
        @Option(help: "Days to keep whole. Default: the storage_keep_days setting (30).") var keepDays: Int?
        @Flag(help: "Print JSON.") var json = false

        func run() async throws {
            let report = try await storageManager(keepDays: keepDays).report()
            if json { return try printJSON(report) }
            print("On this Mac: \(bytes(report.totalLocalBytes))   In Drive only: \(bytes(report.totalOffloadedBytes))   Can free: \(bytes(report.reclaimableBytes))")
            for s in report.sessions {
                var line = "\(s.sessionId)  \(s.ageDays) d  local \(bytes(s.localBytes))"
                if s.offloadedBytes > 0 { line += ", Drive only \(bytes(s.offloadedBytes))" }
                if s.reclaimableBytes > 0 { line += ", can free \(bytes(s.reclaimableBytes))" }
                line += "  [\(s.syncState?.rawValue ?? "not synced")]"
                print(line)
            }
        }
    }

    struct Offload: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Move verified big files to the destination.",
            discussion: "Without SESSION, every session older than --keep-days.")
        @Argument(help: "A session folder.") var session: String?
        @Option(name: .customLong("file"), help: "A path inside the session. Repeat for more.") var files: [String] = []
        @Flag(help: "Also offload a session newer than --keep-days.") var force = false
        @Option(help: "Days to keep whole. Default: the storage_keep_days setting (30).") var keepDays: Int?
        @Flag(help: "Print JSON.") var json = false

        func run() async throws {
            let manager = try storageManager(keepDays: keepDays)
            var results: [OffloadResult] = []
            if let session {
                results.append(try await manager.offload(session: folderURL(session),
                                                         paths: files.isEmpty ? nil : files, force: force))
            } else {
                var policy = await manager.policy
                policy.autoOffload = true
                await manager.setPolicy(policy)
                results = await manager.autoOffload()
            }
            if json { return try printJSON(results) }
            if results.isEmpty { print("Nothing to offload.") }
            for r in results {
                print("\(r.sessionId): freed \(bytes(r.freedBytes)), \(r.offloaded.count) files")
                for (path, why) in r.skipped.sorted(by: { $0.key < $1.key }) { print("  kept \(path): \(why)") }
            }
        }
    }

    struct Fetch: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Bring offloaded files back to this Mac.")
        @Argument(help: "A session folder.") var session: String
        @Option(name: .customLong("file"), help: "A path inside the session. Repeat for more. Default: all.") var files: [String] = []

        func run() async throws {
            let fetched = try await storageManager(keepDays: nil).fetch(
                session: folderURL(session), paths: files.isEmpty ? nil : files
            ) { p in FileHandle.standardError.write(Data("\(Int(p * 100))%\n".utf8)) }
            print("Fetched \(fetched.count) files.")
        }
    }
}
#endif
