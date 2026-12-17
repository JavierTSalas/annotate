import Foundation

/// Scales a PNG so that its long edge is at most `maxLongEdge` pixels.
/// Return nil to keep the original. AnnotateCore has no image codec, so the
/// macOS CLI supplies a CoreGraphics scaler and Linux keeps originals.
public protocol ImageScaling: Sendable {
    func scale(png: Data, maxLongEdge: Int) -> Data?
}

/// Keeps every image as it is.
public struct NoImageScaling: ImageScaling {
    public init() {}
    public func scale(png: Data, maxLongEdge: Int) -> Data? { nil }
}

public enum PNGInfo {
    /// Width and height from the IHDR chunk, or nil when the data is not a PNG.
    public static func size(_ data: Data) -> (width: Int, height: Int)? {
        let b = [UInt8](data.prefix(24))
        guard b.count == 24, b[0..<8] == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
              b[12..<16] == [0x49, 0x48, 0x44, 0x52] else { return nil }
        func be(_ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }
        return (be(16), be(20))
    }
}

/// One compact bundle of a session for a model: moments, the words around
/// them, and screenshots scaled for a model. Strokes are summarized; the raw
/// points stay in `session.json`.
public struct AgentBundle: Codable, Sendable, Equatable {
    public struct Line: Codable, Sendable, Equatable {
        public var at: UTCStamp
        public var clock: String
        public var offsetMs: Int64
        public var speaker: Speaker
        public var text: String
        /// The corrections of the line. Absent when the line is as the recognizer wrote it.
        public var fixes: [TranscriptFix]?

        /// ` (fixed: cube cuddle → kubectl)` for a corrected line, else nothing.
        public var mark: String {
            guard let fixes, !fixes.isEmpty else { return "" }
            return " (fixed: " + fixes.map { "\($0.from) → \($0.to)" }.joined(separator: ", ") + ")"
        }
    }

    public struct Image: Codable, Sendable, Equatable {
        /// Path relative to the bundle (or the session folder when not exported to a folder).
        public var file: String
        public var widthPx: Int?
        public var heightPx: Int?
        public var bytes: Int
        public var scaled: Bool
        /// Base64 PNG, only with `inlineImages`.
        public var base64: String?
    }

    public struct MomentEntry: Codable, Sendable, Equatable {
        public var number: Int
        public var id: String
        public var clock: String
        public var startedAt: UTCStamp
        public var endedAt: UTCStamp
        public var recording: String?
        public var videoOffsetMs: Int64?
        public var videoClock: String?
        public var mode: CanvasMode
        public var ink: String
        /// Shape names of the strokes, for example `circle, underline`.
        public var shapes: String
        /// Union of the stroke boxes: `[min_x, min_y, max_x, max_y]`, fractions of the display.
        public var bbox: [Double]?
        public var image: Image?
        /// The app, window and URL in front at the last pen-up, when Annotate recorded it.
        public var screen: ScreenContext?
        public var saidAround: [Line]
    }

    public struct RecordingEntry: Codable, Sendable, Equatable {
        public var file: String
        public var startedAt: UTCStamp
        public var endedAt: UTCStamp?
        public var durationMs: Int64?
    }

    public var format = "annotate.agent-bundle"
    public var version = 1
    public var howToRead = "All times are UTC. A video offset is the time minus the start of its recording. Moment screenshots show the screen with ink at the last pen-up. bbox values are fractions of the display, origin top left."
    public var sessionId: String
    public var title: String?
    public var startedAt: UTCStamp
    public var endedAt: UTCStamp?
    public var recordings: [RecordingEntry]
    public var moments: [MomentEntry]
    public var transcript: [Line]?
}

public enum AgentExport {
    public struct Options: Sendable {
        /// Long edge for screenshots. 1568 px suits most vision models.
        public var maxImageEdge: Int = 1568
        public var includeTranscript = true
        public var inlineImages = false
        public var from: UTCStamp?
        public var to: UTCStamp?
        public init() {}
    }

    static func line(_ s: TranscriptSegment) -> AgentBundle.Line {
        .init(at: s.startedAt, clock: SessionMarkdown.shortTime(s.startedAt), offsetMs: s.offsetMs, speaker: s.speaker, text: s.text,
              fixes: s.isFixed ? s.fixes : nil)
    }

    static func union(_ strokes: [Stroke]) -> [Double]? {
        let boxes = strokes.filter { !$0.points.isEmpty }.map(\.bbox)
        guard let first = boxes.first else { return nil }
        return boxes.dropFirst().reduce(first) {
            [min($0[0], $1[0]), min($0[1], $1[1]), max($0[2], $1[2]), max($0[3], $1[3])]
        }
    }

    /// Builds the bundle. `imageDir` is where scaled images go, relative names
    /// are `images/<id>.png`. Without `imageDir`, images point at the session folder.
    public static func bundle(_ s: AgentSession, options: Options = Options(), scaler: ImageScaling = NoImageScaling(),
                              imageDir: URL? = nil) throws -> AgentBundle {
        let m = s.manifest
        var entries: [AgentBundle.MomentEntry] = []
        for moment in s.moments(from: options.from, to: options.to) {
            var image: AgentBundle.Image?
            if let src = s.screenshotURL(moment), let original = try? Data(contentsOf: src) {
                let scaled = scaler.scale(png: original, maxLongEdge: options.maxImageEdge)
                let data = scaled ?? original
                let size = PNGInfo.size(data)
                var file = src.path
                if let imageDir {
                    try FileManager.default.createDirectory(at: imageDir, withIntermediateDirectories: true)
                    let name = "\(moment.id).png"
                    try data.write(to: imageDir.appendingPathComponent(name))
                    file = "\(imageDir.lastPathComponent)/\(name)"
                }
                image = .init(file: file, widthPx: size?.width, heightPx: size?.height, bytes: data.count,
                              scaled: scaled != nil, base64: options.inlineImages ? data.base64EncodedString() : nil)
            }
            entries.append(.init(
                number: s.number(of: moment), id: moment.id, clock: SessionMarkdown.shortTime(moment.endedAt),
                startedAt: moment.startedAt, endedAt: moment.endedAt, recording: moment.recording,
                videoOffsetMs: moment.videoOffsetMs,
                videoClock: moment.videoOffsetMs.map { SessionMarkdown.clock($0, milliseconds: true) },
                mode: moment.mode, ink: SessionMarkdown.describeInk(moment.strokes),
                shapes: InkShapes.summary(moment.strokes), bbox: union(moment.strokes),
                image: image, screen: moment.screen ?? s.screen(at: moment.endedAt),
                saidAround: s.saidAround(moment).map(line)))
        }
        return AgentBundle(
            sessionId: m.id, title: m.title, startedAt: m.startedAt, endedAt: m.endedAt,
            recordings: m.recordings.map { .init(file: $0.file, startedAt: $0.startedAt, endedAt: $0.endedAt, durationMs: $0.durationMs) },
            moments: entries,
            transcript: options.includeTranscript ? s.transcript(from: options.from, to: options.to).map(line) : nil)
    }

    /// Markdown for a model: one section per moment with its image and words.
    public static func markdown(_ b: AgentBundle) -> String {
        var out = ["# \(b.title ?? b.sessionId)", ""]
        out.append("Session `\(b.sessionId)`, \(b.startedAt.rfc3339) to \(b.endedAt?.rfc3339 ?? "unknown"). \(b.moments.count) moments.")
        for r in b.recordings {
            out.append("Recording `\(r.file)` starts \(r.startedAt.rfc3339)\(r.durationMs.map { ", length \(SessionMarkdown.clock($0))" } ?? "").")
        }
        out += ["", b.howToRead, ""]
        for e in b.moments {
            out.append("## Moment \(e.number) · \(e.clock)\(e.videoClock.map { " · video \($0)" } ?? "")")
            out.append("")
            if let img = e.image {
                out.append("![Moment \(e.number)](\(img.file))")
                out.append("")
            }
            out.append("- id: `\(e.id)`")
            out.append("- Drawn \(e.startedAt.rfc3339) to \(e.endedAt.rfc3339), mode \(e.mode.rawValue)")
            if let sc = e.screen { out.append("- On screen: \(sc.summary)") }
            out.append("- Ink: \(e.ink)")
            if !e.shapes.isEmpty { out.append("- Shapes: \(e.shapes)") }
            if !e.saidAround.isEmpty {
                out.append("- Said around it:")
                out += e.saidAround.map { "  - [\($0.clock)] \($0.speaker.rawValue): \($0.text)\($0.mark)" }
            }
            out.append("")
        }
        if let t = b.transcript, !t.isEmpty {
            out += ["## Transcript", "", TranscriptFixer.caution, ""]
            out += t.map { "[\($0.clock) +\(SessionMarkdown.clock($0.offsetMs))] \($0.speaker.rawValue): \($0.text)\($0.mark)" }
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    /// Writes `bundle.json`, `bundle.md` and `images/` into `dir`.
    @discardableResult
    public static func write(_ s: AgentSession, to dir: URL, options: Options = Options(),
                             scaler: ImageScaling = NoImageScaling()) throws -> AgentBundle {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var opts = options
        opts.inlineImages = false
        let b = try bundle(s, options: opts, scaler: scaler, imageDir: dir.appendingPathComponent("images", isDirectory: true))
        try AnnotateJSON.encoder().encode(b).write(to: dir.appendingPathComponent("bundle.json"))
        try Data(markdown(b).utf8).write(to: dir.appendingPathComponent("bundle.md"))
        return b
    }
}
