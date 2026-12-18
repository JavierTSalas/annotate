import AnnotateCore
import ArgumentParser
import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif

// Agent tools: export a session for a model, query moments and transcript by
// time, and serve sessions over MCP. All of them are read-only.

/// Prints only the message, without the usage text of a ValidationError.
struct AgentCLIError: Error, CustomStringConvertible {
    let description: String
    init(_ error: Error) { description = String(describing: error) }
    init(_ text: String) { description = text }
}

/// Options shared by the agent commands.
struct AgentRootOption: ParsableArguments {
    @Option(help: "The folder that holds the sessions. Default: the sessions folder in settings, else ~/Movies/Annotate")
    var root: String?

    var url: URL {
        if let root { return folderURL(root) }
        return (try? AnnotateSettings.load())?.sessionsRootURL ?? defaultRoot()
    }

    func open(_ session: String) throws -> AgentSession {
        do { return try AgentSession.open(session, root: url) } catch {
            throw AgentCLIError(error)
        }
    }

    func resolve(_ time: String?, _ s: AgentSession) throws -> UTCStamp? {
        guard let time else { return nil }
        do { return try s.resolve(time) } catch { throw AgentCLIError(error) }
    }
}

let sessionHelp = ArgumentHelp("The session: a folder path, the folder name, a unique part of it, a word of the title, or \"latest\".")
let timeHelp = "UTC (2026-12-17T04:52:13Z), clock time on the session day (04:52), or video offset (+00:03:14)."

/// The scaler for screenshots. CoreGraphics on macOS; Linux keeps originals.
func agentImageScaler() -> ImageScaling {
    #if canImport(ImageIO)
    return CoreGraphicsScaler()
    #else
    return NoImageScaling()
    #endif
}

/// Video frames for `read_frame` and `annotate frame`. AVFoundation on macOS.
func agentFrameExtractor() -> FrameExtracting? {
    #if canImport(AVFoundation) && canImport(ImageIO)
    return AVFrameExtractor()
    #else
    return nil
    #endif
}

#if canImport(AVFoundation) && canImport(ImageIO)
struct AVFrameExtractor: FrameExtracting {
    struct Failed: Error, CustomStringConvertible { let description: String }

    /// Holds the result of the asynchronous generator until the caller reads it.
    private final class Box: @unchecked Sendable {
        var image: CGImage?
        var error: Error?
    }

    /// Waits for one frame. The CLI and the MCP loop are synchronous.
    private static func image(_ gen: AVAssetImageGenerator, at time: CMTime) throws -> CGImage {
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        gen.generateCGImageAsynchronously(for: time) { image, _, error in
            box.image = image
            box.error = error
            done.signal()
        }
        done.wait()
        if let image = box.image { return image }
        throw box.error ?? Failed(description: "No frame at \(time.seconds) s")
    }

    func frame(video: URL, offsetMs: Int64, maxLongEdge: Int) throws -> Data {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxLongEdge, height: maxLongEdge)
        gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        let image = try Self.image(gen, at: CMTime(value: offsetMs, timescale: 1000))
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else {
            throw Failed(description: "Cannot encode PNG")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw Failed(description: "Cannot encode PNG") }
        return out as Data
    }
}
#endif

#if canImport(ImageIO)
struct CoreGraphicsScaler: ImageScaling {
    func scale(png: Data, maxLongEdge: Int) -> Data? {
        guard let src = CGImageSourceCreateWithData(png as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              max(w, h) > maxLongEdge else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxLongEdge,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, thumb, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}
#endif

extension Sessions {
    struct Export: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Export a session as one bundle for an agent: moments, the words around them, scaled screenshots.",
            discussion: """
            With --out, writes bundle.json, bundle.md and images/ into that folder. \
            Without --out, prints the bundle. Screenshots are scaled to --max-edge on macOS.
            """)
        @Argument(help: sessionHelp) var session: String
        @Flag(help: "Shape the export for a model. This is the only export kind today.") var forAgent = false
        @Option(help: "json or md.") var format: Format = .json
        @Option(help: "Write the bundle into this folder.") var out: String?
        @Option(help: "Long edge of screenshots in pixels.") var maxEdge = 1568
        @Flag(help: "Put each screenshot into the JSON as base64.") var inlineImages = false
        @Flag(help: "Leave out the full transcript. Moments keep their words.") var noTranscript = false
        @Option(help: ArgumentHelp("Only moments and lines after this time. \(timeHelp)")) var from: String?
        @Option(help: ArgumentHelp("Only moments and lines before this time. \(timeHelp)")) var to: String?
        @OptionGroup var root: AgentRootOption

        enum Format: String, ExpressibleByArgument { case json, md }

        func run() throws {
            let s = try root.open(session)
            var o = AgentExport.Options()
            o.maxImageEdge = maxEdge
            o.inlineImages = inlineImages
            o.includeTranscript = !noTranscript
            o.from = try root.resolve(from, s)
            o.to = try root.resolve(to, s)
            if let out {
                let dir = folderURL(out)
                let b = try AgentExport.write(s, to: dir, options: o, scaler: agentImageScaler())
                print("\(dir.path): \(b.moments.count) moments, \(b.transcript?.count ?? 0) transcript lines")
                return
            }
            let b = try AgentExport.bundle(s, options: o, scaler: agentImageScaler())
            switch format {
            case .json: try printJSON(b)
            case .md: print(AgentExport.markdown(b))
            }
        }
    }
}

struct MomentsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "moments",
        abstract: "List the moments of a session, or find the moment at a time.")
    @Argument(help: sessionHelp) var session: String
    @Option(help: ArgumentHelp("The moment at this time, or the nearest within 2 minutes. \(timeHelp)")) var at: String?
    @Option(help: ArgumentHelp("Moments after this time. \(timeHelp)")) var from: String?
    @Option(help: ArgumentHelp("Moments before this time. \(timeHelp)")) var to: String?
    @Flag(help: "Print JSON.") var json = false
    @OptionGroup var root: AgentRootOption

    func run() throws {
        let s = try root.open(session)
        var o = AgentExport.Options()
        o.includeTranscript = false
        if let at {
            let m: Moment
            do { m = try s.moment(at) } catch { throw AgentCLIError(error) }
            (o.from, o.to) = (m.startedAt, m.endedAt)
        } else {
            o.from = try root.resolve(from, s)
            o.to = try root.resolve(to, s)
        }
        let moments = try AgentExport.bundle(s, options: o).moments
        if json { return try printJSON(moments) }
        if moments.isEmpty { print("No moments.") }
        for e in moments {
            print("\(e.number). \(e.clock)\(e.videoClock.map { "  video \($0)" } ?? "")  \(e.shapes)  \(e.ink)")
            if let img = e.image { print("   \(img.file)") }
            for l in e.saidAround { print("   [\(l.clock)] \(l.speaker.rawValue): \(l.text)") }
        }
    }
}

struct TranscriptCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcript",
        abstract: "Print the transcript of a session, or a window of it.")
    @Argument(help: sessionHelp) var session: String
    @Option(help: ArgumentHelp("Start. \(timeHelp)")) var from: String?
    @Option(help: ArgumentHelp("End. \(timeHelp)")) var to: String?
    @Option(help: ArgumentHelp("Center of a window. \(timeHelp)")) var around: String?
    @Option(help: "Seconds on each side of --around.") var window = 30
    @Flag(help: "Print JSON.") var json = false
    @OptionGroup var root: AgentRootOption

    func run() throws {
        let s = try root.open(session)
        var start = try root.resolve(from, s), end = try root.resolve(to, s)
        if let center = try root.resolve(around, s) {
            start = center.advanced(byMilliseconds: -Int64(window) * 1000)
            end = center.advanced(byMilliseconds: Int64(window) * 1000)
        }
        let lines = s.transcript(from: start, to: end)
        if json { return try printJSON(lines) }
        if s.transcript.isEmpty { print("No transcript yet.") }
        for l in lines {
            print("[\(AgentTime.clock(l.startedAt)) +\(SessionMarkdown.clock(l.offsetMs))] \(l.speaker.rawValue): \(l.text)")
        }
    }
}

struct MCPCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Serve sessions to an agent over the Model Context Protocol on stdio.",
        discussion: """
        Read tools: list_sessions, read_session, list_moments, read_moment, read_transcript, \
        read_timeline, read_frame, read_work, list_action_items, read_dictionary. \
        Work tools: add_action_item, update_action_item, log_work, set_summary. They write only \
        work.json and WORK.md in a session folder. An agent sees the follow-ups of the summary \
        as F1, F2, and settles one with update_action_item: a status, a note and the link of its fix. \
        Dictionary tools: add_dictionary_term, update_dictionary_term, correct_transcript. An agent \
        cannot delete or pin a term, change a term that the person typed, or bring back a term \
        that the person ignored. `annotate dictionary changes` lists what agents changed. \
        --read-only leaves out the work tools and the dictionary tools that write. \
        --only serves one session and no other: the demo run of the app uses it. \
        Add it to an MCP client as the command `annotate mcp`.
        """)
    @Option(help: "Long edge of screenshots in pixels.") var maxEdge = 1568
    @Flag(help: "Offer only the read tools.") var readOnly = false
    @Flag(help: "Serve no dictionary: agents do not read it, and their work does not teach it.") var noDictionary = false
    @Option(help: "Serve this dictionary file and not the one in the support folder.") var dictionary: String?
    @Option(help: "Serve one session only: its folder name. The client cannot list or open another session.") var only: String?
    @OptionGroup var root: AgentRootOption

    func run() throws {
        if let only, !FileManager.default.fileExists(atPath: root.url.appendingPathComponent(only).appendingPathComponent("session.json").path) {
            throw AgentCLIError("No session \(only) in \(root.url.path). --only takes the folder name of a session.")
        }
        let store = dictionary.map { DictionaryStore(url: URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)) } ?? DictionaryStore()
        MCPServer(root: root.url, scaler: agentImageScaler(), maxImageEdge: maxEdge,
                  readOnly: readOnly, frames: agentFrameExtractor(),
                  dictionary: noDictionary ? nil : store, activity: AgentActivityLog(), only: only).run()
    }
}

struct TimelineCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "timeline",
        abstract: "Print a session minute by minute: moments, spoken lines and action items.")
    @Argument(help: sessionHelp) var session: String
    @Option(help: ArgumentHelp("Start. \(timeHelp)")) var from: String?
    @Option(help: ArgumentHelp("End. \(timeHelp)")) var to: String?
    @Option(help: "Minutes per row.") var minutes = 1
    @Flag(help: "Keep minutes where nothing happened.") var includeEmpty = false
    @Flag(help: "Print JSON.") var json = false
    @OptionGroup var root: AgentRootOption

    func run() throws {
        let s = try root.open(session)
        let b = AgentTimeline.build(s, work: WorkStore.load(s), bucketMs: Int64(max(1, minutes)) * 60_000,
                                    from: try root.resolve(from, s), to: try root.resolve(to, s), includeEmpty: includeEmpty)
        if json { return try printJSON(b) }
        print(AgentTimeline.markdown(b), terminator: "")
    }
}

struct FrameCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "frame",
        abstract: "Save the recorded screen at a time as PNG. Needs macOS.")
    @Argument(help: sessionHelp) var session: String
    @Option(help: ArgumentHelp("The time. \(timeHelp)")) var at: String
    @Option(help: "The PNG file to write.") var out: String
    @Option(help: "Long edge in pixels.") var maxEdge = 1568
    @OptionGroup var root: AgentRootOption

    func run() throws {
        let s = try root.open(session)
        guard let t = try root.resolve(at, s) else { return }
        guard let frames = agentFrameExtractor() else { throw AgentCLIError("Video frames need the macOS build of annotate.") }
        guard let pos = s.videoPosition(of: t) else { throw AgentCLIError("No recording covers \(t.rfc3339).") }
        let png = try frames.frame(video: s.folder.appendingPathComponent(pos.file), offsetMs: pos.offsetMs, maxLongEdge: maxEdge)
        let url = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
        try png.write(to: url)
        print("\(url.path): \(t.rfc3339), video \(SessionMarkdown.clock(pos.offsetMs, milliseconds: true))")
    }
}

/// `annotate work`: the same work tools as the MCP server.
struct WorkCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "work",
        abstract: "Read and record agent work on a session: summary, action items, work log.",
        discussion: "Writes only work.json and WORK.md in the session folder.",
        subcommands: [Show.self, Items.self, Add.self, Set.self, Log.self, Summary.self])

    static func status(_ raw: String?) throws -> SessionWork.Status? {
        guard let raw else { return nil }
        guard let st = SessionWork.Status(rawValue: raw) else {
            throw AgentCLIError("Status must be one of open, in_progress, done, wont_do.")
        }
        return st
    }

    struct ScreenOptions: ParsableArguments {
        @Option(help: "The app on screen.") var app: String?
        @Option(help: "The window or tab title.") var window: String?
        @Option(help: "The URL on screen.") var url: String?
        @Option(help: "A short name for the screen. Items group by it.") var screenName: String?
        var screen: SessionWork.Screen? {
            let s = SessionWork.Screen(app: app, window: window, url: url, name: screenName)
            return s.isEmpty ? nil : s
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print WORK.md, or work.json with --json.")
        @Argument(help: sessionHelp) var session: String
        @Flag(help: "Print JSON.") var json = false
        @OptionGroup var root: AgentRootOption
        func run() throws {
            let s = try root.open(session)
            let w = WorkStore.load(s)
            if json { return try printJSON(w) }
            print(WorkMarkdown.render(w, session: s))
        }
    }

    struct Items: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List action items, filtered and grouped.")
        @Argument(help: sessionHelp) var session: String
        @Option(help: "open, in_progress, done or wont_do.") var status: String?
        @Option(help: "Only items with this theme.") var theme: String?
        @Option(help: "screen, theme, status or minute.") var groupBy = "screen"
        @Flag(help: "Print JSON.") var json = false
        @OptionGroup var root: AgentRootOption
        func run() throws {
            let s = try root.open(session)
            let w = WorkStore.load(s)
            let st = try WorkCommand.status(status)
            let items = w.items.filter { i in (st.map { i.status == $0 } ?? true) && (theme.map { i.themes.contains($0.lowercased()) } ?? true) }
            guard let g = SessionWork.Grouping(rawValue: groupBy) else { throw AgentCLIError("Group by screen, theme, status or minute.") }
            let groups = w.grouped(by: g, items: items)
            if json { return try printJSON(groups.map { ["key": .string($0.key), "items": try JSONValue.encode($0.items)] as JSONValue }) }
            if items.isEmpty { print("No action items.") }
            for group in groups {
                print("\(group.key):")
                group.items.forEach { print("  " + WorkMarkdown.itemLine($0) + (w.fix(for: $0.id)?.link.map { " · fix <\($0)>" } ?? "")) }
            }
            // The follow-ups of the summary that no item tracks: open, with no theme.
            guard theme == nil, st == nil || st == .open else { return }
            let open = w.followUps(of: SessionInsights.load(folder: s.folder)).filter { $0.item == nil }
            guard !open.isEmpty else { return }
            print("Follow-ups of the summary, with no action item yet:")
            open.forEach { print("  " + $0.line) }
            print("Settle one: annotate work set <session> F1 --status done --note \"What you did\" --link <url>")
        }
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add an action item. Prints its id.")
        @Argument(help: sessionHelp) var session: String
        @Option(help: "What to do.") var title: String
        @Option(help: "What was seen and said.") var detail: String?
        @Option(help: ArgumentHelp("When it came up. \(timeHelp)")) var at: String?
        @Option(help: "The moment: id, number or time.") var moment: String?
        @Option(help: "A theme. Repeat for more.") var theme: [String] = []
        @Option(help: "open, in_progress, done or wont_do.") var status: String?
        @Option(help: "For example high, medium, low.") var priority: String?
        @Option(help: "Who does it.") var owner: String?
        @Option(help: "Author of the entry.") var by: String?
        @OptionGroup var screen: ScreenOptions
        @OptionGroup var root: AgentRootOption
        func run() throws {
            let s = try root.open(session)
            var n = WorkStore.NewItem(title: title)
            n.detail = detail
            n.at = try root.resolve(at, s)
            n.moment = moment
            n.screen = screen.screen
            n.themes = theme
            n.status = try WorkCommand.status(status) ?? .open
            n.priority = priority
            n.owner = owner
            n.by = by
            do { print(WorkMarkdown.itemLine(try WorkStore.add(n, to: s))) } catch { throw AgentCLIError(error) }
        }
    }

    struct Set: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Change an action item: status, fields, a note.")
        @Argument(help: sessionHelp) var session: String
        @Argument(help: "The item id, for example A3, or a follow-up of the summary, for example F1.") var id: String
        @Option(help: "open, in_progress, done or wont_do.") var status: String?
        @Option(help: "New title.") var title: String?
        @Option(help: "New detail.") var detail: String?
        @Option(help: "Add a theme. Repeat for more.") var theme: [String] = []
        @Option(help: "Priority.") var priority: String?
        @Option(help: "Owner.") var owner: String?
        @Option(help: "What changed or why.") var note: String?
        @Option(help: "The commit, PR or ticket URL of the change that did it. It is logged as a fix.") var link: String?
        @Option(help: "Author of the change.") var by: String?
        @OptionGroup var screen: ScreenOptions
        @OptionGroup var root: AgentRootOption
        func run() throws {
            let s = try root.open(session)
            var c = WorkStore.ItemChange()
            c.status = try WorkCommand.status(status)
            c.title = title
            c.detail = detail
            c.addThemes = theme
            c.priority = priority
            c.owner = owner
            c.note = note
            c.by = by
            c.screen = screen.screen
            do {
                let done = try WorkStore.change(try WorkStore.itemID(id, by: by, in: s), c, fix: link, in: s)
                print(WorkMarkdown.itemLine(done.item))
                if let link = done.fix?.link { print("Fix logged for \(done.item.id): <\(link)>") }
            } catch { throw AgentCLIError(error) }
        }
    }

    struct Log: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add a work log entry: worked_on, fix or note.")
        @Argument(help: sessionHelp) var session: String
        @Argument(help: "worked_on, fix or note.") var kind: String
        @Argument(help: "The text.") var text: String
        @Option(help: "An action item id, or a follow-up of the summary (F1). Repeat for more.") var item: [String] = []
        @Option(help: "A PR, commit or ticket URL.") var link: String?
        @Option(help: "Author of the entry.") var by: String?
        @OptionGroup var root: AgentRootOption
        func run() throws {
            let s = try root.open(session)
            guard let k = SessionWork.LogEntry.Kind(rawValue: kind) else { throw AgentCLIError("Kind must be worked_on, fix or note.") }
            do {
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WorkStore.Failure.empty("text") }
                let e = try WorkStore.log(k, text, items: try item.map { try WorkStore.itemID($0, by: by, in: s) }, link: link, by: by, in: s)
                print("Logged \(e.kind.rawValue) at \(e.at.rfc3339)")
            } catch { throw AgentCLIError(error) }
        }
    }

    struct Summary: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Set the session summary.")
        @Argument(help: sessionHelp) var session: String
        @Argument(help: "The summary, Markdown.") var text: String
        @Option(help: "Author.") var by: String?
        @OptionGroup var root: AgentRootOption
        func run() throws {
            let s = try root.open(session)
            do { print("Summary saved at \(try WorkStore.setSummary(text, by: by, in: s).updatedAt.rfc3339)") } catch { throw AgentCLIError(error) }
        }
    }
}
