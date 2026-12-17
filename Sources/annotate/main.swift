import AnnotateCore
import ArgumentParser
import Foundation

struct Annotate: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "annotate",
        abstract: "Mark the moment. Control Annotate and work with its sessions.",
        discussion: """
        A session is one folder. `SESSION.md` gives the timeline as text. \
        Every file name carries a UTC time, so a screenshot time minus the \
        recording time is the offset into the video.
        """,
        version: AnnotateVersion.current,
        subcommands: rootSubcommands()
    )
}

/// The commands under `annotate`. Each workstream has one slot.
///
/// Rules for a pull request:
/// - Change only the `list +=` line under your own heading.
/// - Do not move, join or delete the heading lines. The unchanged lines
///   between two slots let git merge two pull requests with no conflict.
/// - Define your commands in your own file, not in this file.
func rootSubcommands() -> [ParsableCommand.Type] {
    var list: [ParsableCommand.Type] = [Sessions.self, Simulate.self]

    // A. Ink and control: `Sources/annotate/ControlCommands.swift`
    list += [StatusCommand.self, PenCommand.self, ToolCommand.self, DrawCommand.self, UndoCommand.self, RedoCommand.self, ClearCommand.self, ModeCommand.self, BenchCommand.self, HotkeyCommand.self]

    // B. Capture: `Sources/annotate/CaptureCommands.swift`
    list += captureSubcommands

    // C. Drive sync: `Sources/annotate/SyncCommands.swift`
    list += DriveCommands.all

    // F. Transcript: `Sources/annotate/TranscribeCommands.swift`
    list += transcribeSubcommands

    // G. Onboarding and settings: `Sources/annotate/SettingsCommands.swift`
    list += settingsSubcommands

    // J. Agent tools: `Sources/annotate/AgentCommands.swift`
    list += [MomentsCommand.self, TranscriptCommand.self, TimelineCommand.self, FrameCommand.self, WorkCommand.self, MCPCommand.self]

    // K. Meeting review: `Sources/annotate/ReviewCommands.swift`
    list += [Review.self]

    // L. Meetings: `Sources/annotate/MeetingCommands.swift`
    list += [Meetings.self]

    // M. Dictionary: `Sources/annotate/DictionaryCommands.swift`
    list += [DictionaryCommand.self]

    // N. Agent demo: `Sources/annotate/DemoCommands.swift`
    list += [DemoCommand.self]

    // O. Cues: `Sources/annotate/CueCommands.swift`
    list += [CuesCommand.self]

    return list
}

/// The commands under `annotate sessions`. The same rules apply.
func sessionsSubcommands() -> [ParsableCommand.Type] {
    var list: [ParsableCommand.Type] = [
        Sessions.List.self, Sessions.Show.self, Sessions.Verify.self, Sessions.Rebuild.self,
    ]

    // J. Agent tools
    list += [Sessions.Export.self]

    // K. Meeting review
    list += [Sessions.Render.self]

    // L. Sessions app: `Sources/annotate/LibraryCommands.swift`
    list += [Sessions.Library.self, Sessions.Review.self, Sessions.Insights.self]

    return list
}

func defaultRoot() -> URL {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Movies", isDirectory: true)
        .appendingPathComponent("Annotate", isDirectory: true)
}

func folderURL(_ path: String) -> URL {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
}

func printJSON<T: Encodable>(_ value: T) throws {
    // Write straight to the file descriptor, so a redirect gets the JSON even if the process ends early.
    var data = try AnnotateJSON.encoder().encode(value)
    data.append(0x0A)
    FileHandle.standardOutput.write(data)
}

struct Sessions: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List, show, verify and repair session folders.",
        subcommands: sessionsSubcommands()
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the sessions in a folder, newest first.")
        @Option(help: "The folder that holds the sessions. Default: ~/Movies/Annotate") var root: String?
        @Flag(help: "Print JSON.") var json = false

        struct Row: Encodable {
            var id: String, path: String, startedAt: UTCStamp, moments: Int, recordings: Int, transcript: Bool
        }

        func run() throws {
            let rootURL = root.map(folderURL) ?? defaultRoot()
            let folders = (try? FileManager.default.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil)) ?? []
            let rows = folders.compactMap { folder -> Row? in
                guard let m = try? SessionStore.load(folder: folder) else { return nil }
                return Row(id: m.id, path: folder.path, startedAt: m.startedAt, moments: m.moments.count,
                           recordings: m.recordings.count, transcript: m.transcript != nil)
            }.sorted { $0.startedAt > $1.startedAt }
            if json { return try printJSON(rows) }
            if rows.isEmpty { print("No sessions in \(rootURL.path)") }
            for r in rows {
                print("\(r.id)  moments: \(r.moments)  recordings: \(r.recordings)  transcript: \(r.transcript ? "yes" : "no")")
            }
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print a session as Markdown or JSON.")
        enum Format: String, ExpressibleByArgument { case md, json }
        @Argument(help: "The session folder.") var folder: String
        @Option(help: "md or json.") var format: Format = .md

        func run() throws {
            let url = folderURL(folder)
            let manifest = try SessionStore.load(folder: url)
            switch format {
            case .json: try printJSON(manifest)
            case .md: print(SessionMarkdown.render(manifest, transcript: (try? SessionStore.loadTranscript(folder: url)) ?? []))
            }
        }
    }

    struct Verify: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Check a session folder against the session format. Exit code 1 on errors.")
        @Argument(help: "The session folder.") var folder: String
        @Flag(help: "Print JSON.") var json = false

        struct Output: Encodable {
            struct Item: Encodable { var severity: String, message: String }
            var valid: Bool, moments: Int, recordings: Int, issues: [Item]
        }

        func run() throws {
            let report = SessionVerifier.verify(folder: folderURL(folder))
            if json {
                try printJSON(Output(valid: report.isValid, moments: report.manifest?.moments.count ?? 0,
                                     recordings: report.manifest?.recordings.count ?? 0,
                                     issues: report.issues.map { .init(severity: $0.severity.rawValue, message: $0.message) }))
            } else {
                report.issues.forEach { print($0) }
                if let m = report.manifest, report.isValid {
                    print("OK: \(m.moments.count) moments, \(m.recordings.count) recordings, \(report.issues.count) warnings")
                }
            }
            if !report.isValid { throw ExitCode(1) }
        }
    }

    struct Rebuild: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Restore session.json and SESSION.md from events.jsonl, for example after a crash.")
        @Argument(help: "The session folder.") var folder: String

        func run() throws {
            let manifest = try SessionStore.rebuild(folder: folderURL(folder))
            print("Rebuilt \(manifest.id): \(manifest.moments.count) moments, \(manifest.recordings.count) recordings")
        }
    }
}

struct Simulate: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Write a synthetic session through the real engine. It needs no screen and no permissions.")
    @Option(help: "The folder to create the session in.") var out: String
    @Option(help: "Session start as UTC, for example 2026-12-17T04:48:59.120Z. Default: now.") var start: String?
    @Option(help: "Session title.") var title: String = "Simulated session"

    func run() throws {
        var startedAt = UTCStamp.now()
        if let start {
            guard let parsed = UTCStamp(start) else { throw ValidationError("Not a UTC time: \(start)") }
            startedAt = parsed
        }
        let root = folderURL(out)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try SessionSimulator.run(root: root, startedAt: startedAt, title: title)
        print(folder.path)
    }
}

// Parse and run by hand in an async function. In top-level code on Linux,
// `await Annotate.main()` resolves to the synchronous `main()`, which
// refuses an async root command. Do not replace this with `Annotate.main()`.
func runAnnotate() async {
    do {
        var command = try Annotate.parseAsRoot()
        if var asyncCommand = command as? AsyncParsableCommand {
            try await asyncCommand.run()
        } else {
            try command.run()
        }
    } catch {
        Annotate.exit(withError: error)
    }
}

await runAnnotate()
