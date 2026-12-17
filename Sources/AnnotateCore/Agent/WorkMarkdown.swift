import Foundation

/// `WORK.md`: the agent work of a session as text, grouped by screen.
public enum WorkMarkdown {
    static let box: [SessionWork.Status: String] = [.open: "[ ]", .inProgress: "[~]", .done: "[x]", .wontDo: "[-]"]

    public static func itemLine(_ i: SessionWork.Item) -> String {
        var line = "\(box[i.status]!) **\(i.id)** \(AgentTime.clock(i.at))"
        if let v = i.videoOffsetMs { line += " (video \(SessionMarkdown.clock(v)))" }
        line += " \(i.title) · \(i.status.rawValue)"
        if !i.themes.isEmpty { line += " · " + i.themes.map { "#\($0)" }.joined(separator: " ") }
        if let p = i.priority { line += " · priority \(p)" }
        if let o = i.owner { line += " · owner \(o)" }
        return line
    }

    public static func render(_ w: SessionWork, session s: AgentSession) -> String {
        let c = w.counts
        var out = ["# Work: \(s.manifest.title ?? s.manifest.id)", ""]
        out.append("Session `\(s.manifest.id)`. Written by agents through `annotate mcp` or `annotate work`. All times are UTC.")
        out.append("")
        out.append("Items: \(c.total) · open \(c.open) · in progress \(c.inProgress) · done \(c.done) · won't do \(c.wontDo)")
        out.append("")
        out += ["## Summary", ""]
        if let sum = w.summary {
            out.append(sum.text)
            out.append("")
            out.append("_Updated \(sum.updatedAt.rfc3339)\(sum.by.map { " by \($0)" } ?? "")._")
        } else {
            out.append("No summary yet.")
        }
        out.append("")
        if !w.items.isEmpty {
            out += ["## Action items by screen", ""]
            for g in w.grouped(by: .screen) {
                out.append("### \(g.key)")
                out.append("")
                let screens = g.items.compactMap(\.screen)
                let facts = [screens.lazy.compactMap(\.app).first.map { "App: \($0)" },
                             screens.lazy.compactMap(\.window).first.map { "Window: \($0)" },
                             screens.lazy.compactMap(\.url).first.map { "URL: <\($0)>" }].compactMap { $0 }
                if !facts.isEmpty { out.append(facts.joined(separator: " · ")); out.append("") }
                for i in g.items {
                    out.append("- " + itemLine(i))
                    if let d = i.detail { out.append("  \(d)") }
                    if let shot = i.screenshot { out.append("  ![\(i.id)](\(shot))") }
                    for n in i.notes { out.append("  - \(AgentTime.clock(n.at))\(n.by.map { " \($0)" } ?? ""): \(n.text)") }
                }
                out.append("")
            }
            out += ["## Themes", ""]
            for g in w.grouped(by: .theme) {
                out.append("- **\(g.key)**: " + g.items.map { "\($0.id) (\($0.status.rawValue))" }.joined(separator: ", "))
            }
            out.append("")
        }
        if !w.log.isEmpty {
            out += ["## Work log", ""]
            for e in w.log {
                var line = "- \(e.at.rfc3339) **\(e.kind.rawValue)**"
                if let by = e.by { line += " by \(by)" }
                if !e.items.isEmpty { line += " (\(e.items.joined(separator: ", ")))" }
                line += ": \(e.text)"
                if let link = e.link { line += " <\(link)>" }
                out.append(line)
            }
            out.append("")
        }
        return out.joined(separator: "\n")
    }
}

/// Turns a recording position into a PNG. The macOS CLI supplies an
/// AVFoundation extractor; other platforms have none.
public protocol FrameExtracting: Sendable {
    func frame(video: URL, offsetMs: Int64, maxLongEdge: Int) throws -> Data
}

/// The session minute by minute: moments with screenshots, spoken lines and action items.
public enum AgentTimeline {
    public struct Bucket: Codable, Sendable, Equatable {
        public struct MomentRef: Codable, Sendable, Equatable {
            public var number: Int
            public var id: String
            public var clock: String
            public var shapes: String
            public var ink: String
            public var screenshot: String?
        }
        public struct ItemRef: Codable, Sendable, Equatable {
            public var id: String
            public var title: String
            public var status: SessionWork.Status
            public var screen: String?
            public var themes: [String]
        }
        public var start: UTCStamp
        public var clock: String
        public var videoOffsetMs: Int64?
        public var recording: String?
        public var moments: [MomentRef]
        public var said: [AgentBundle.Line]
        public var items: [ItemRef]
        /// The screen in front at the start of the minute, then each change in it.
        public var screens: [ScreenChange]
        public var isEmpty: Bool { moments.isEmpty && said.isEmpty && items.isEmpty && screens.allSatisfy { $0.at < start } }
    }

    /// Buckets of `bucketMs` from the session start. Empty buckets are dropped unless `includeEmpty`.
    public static func build(_ s: AgentSession, work: SessionWork, bucketMs: Int64 = 60_000,
                             from: UTCStamp? = nil, to: UTCStamp? = nil, includeEmpty: Bool = false) -> [Bucket] {
        let m = s.manifest
        let step = max(bucketMs, 1_000)
        let lastEvent = ([m.endedAt] + m.recordings.map(\.endedAt) + [m.moments.last?.endedAt, s.transcript.last?.endedAt, work.items.map(\.at).max()])
            .compactMap { $0 }.max() ?? m.startedAt
        // Align to the whole minute (or bucket) in UTC so clock labels read cleanly.
        let origin = m.startedAt.millisecondsSinceEpoch - m.startedAt.millisecondsSinceEpoch % step
        var start = UTCStamp(millisecondsSinceEpoch: origin)
        var out: [Bucket] = []
        while start <= lastEvent, out.count < 10_000 {
            let end = start.advanced(byMilliseconds: step)
            defer { start = end }
            if let from, end <= from { continue }
            if let to, start > to { break }
            let moments = m.moments.filter { $0.endedAt >= start && $0.endedAt < end }.map {
                Bucket.MomentRef(number: s.number(of: $0), id: $0.id, clock: AgentTime.clock($0.endedAt),
                                 shapes: InkShapes.summary($0.strokes), ink: SessionMarkdown.describeInk($0.strokes),
                                 screenshot: $0.screenshot)
            }
            let said = s.transcript.filter { $0.startedAt >= start && $0.startedAt < end }.map(AgentExport.line)
            let items = work.items.filter { $0.at >= start && $0.at < end }.map {
                Bucket.ItemRef(id: $0.id, title: $0.title, status: $0.status, screen: $0.screen?.groupKey, themes: $0.themes)
            }
            let video = s.videoPosition(of: max(start, m.recordings.first?.startedAt ?? start))
            let b = Bucket(start: start, clock: String(start.rfc3339.dropFirst(11).prefix(5)) + "Z",
                           videoOffsetMs: video.map { max(0, $0.offsetMs) }, recording: video?.file,
                           moments: moments, said: said, items: items,
                           screens: s.screenChanges(from: start, to: end))
            if includeEmpty || !b.isEmpty { out.append(b) }
        }
        return out
    }

    public static func markdown(_ buckets: [Bucket]) -> String {
        var out: [String] = []
        for b in buckets {
            out.append("## \(b.clock)\(b.videoOffsetMs.map { " · video \(SessionMarkdown.clock($0))" } ?? "")")
            for sc in b.screens { out.append("- On screen from \(AgentTime.clock(sc.at)): \(sc.screen.summary)") }
            if b.isEmpty { out.append("Nothing happened."); out.append(""); continue }
            for mo in b.moments {
                out.append("- Moment \(mo.number) at \(mo.clock): \(mo.shapes.isEmpty ? mo.ink : "\(mo.shapes), \(mo.ink)")")
                if let shot = mo.screenshot { out.append("  ![Moment \(mo.number)](\(shot))") }
            }
            for l in b.said { out.append("- [\(l.clock)] \(l.speaker.rawValue): \(l.text)\(l.mark)") }
            for i in b.items {
                out.append("- \(WorkMarkdown.box[i.status]!) \(i.id) \(i.title)\(i.screen.map { " · \($0)" } ?? "")\(i.themes.isEmpty ? "" : " · " + i.themes.map { "#\($0)" }.joined(separator: " "))")
            }
            out.append("")
        }
        return out.isEmpty ? "Nothing in that range.\n" : out.joined(separator: "\n")
    }
}
