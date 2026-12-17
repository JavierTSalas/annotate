import AnnotateCore
import ArgumentParser
import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

// Agent tools: export a session for a model, query moments and transcript by
// time, and serve sessions over MCP. All of them are read-only.

/// Prints only the message, without the usage text of a ValidationError.
struct AgentCLIError: Error, CustomStringConvertible {
    let description: String
    init(_ error: Error) { description = String(describing: error) }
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
        abstract: "Serve sessions to an agent over the Model Context Protocol on stdio. Read-only.",
        discussion: """
        Tools: list_sessions, read_session, list_moments, read_moment, read_transcript. \
        Add it to an MCP client as the command `annotate mcp`.
        """)
    @Option(help: "Long edge of screenshots in pixels.") var maxEdge = 1568
    @OptionGroup var root: AgentRootOption

    func run() throws {
        MCPServer(root: root.url, scaler: agentImageScaler(), maxImageEdge: maxEdge).run()
    }
}
