import Foundation

/// What the Work tab of a session shows, and the few changes the person makes there.
///
/// Pure where it can be, so tests drive it without the app. A change by the
/// person goes through `WorkStore` with the author "me", the same lock and the
/// same file as an agent.
public enum WorkBoard {
    /// The author of a change that the person makes in the app.
    public static let me = "me"

    /// Seconds after a write in which the header says that an agent is working.
    public static let freshSeconds: TimeInterval = 30

    public struct Filter: Sendable, Equatable {
        /// Nil: every status.
        public var status: SessionWork.Status?
        /// Nil: every theme.
        public var theme: String?
        public init(status: SessionWork.Status? = nil, theme: String? = nil) {
            self.status = status
            self.theme = theme
        }
        public var isEmpty: Bool { status == nil && theme == nil }
    }

    public struct Section: Sendable, Equatable, Identifiable {
        public var id: String { screen }
        /// The screen, for example "Snack Budget · Q4 — Browser".
        public var screen: String
        public var items: [SessionWork.Item]
    }

    /// The items that pass the filter, grouped by screen, each group in time order.
    public static func sections(_ work: SessionWork, filter: Filter = Filter()) -> [Section] {
        let kept = work.items.filter { item in
            (filter.status.map { item.status == $0 } ?? true) && (filter.theme.map { item.themes.contains($0) } ?? true)
        }
        return work.grouped(by: .screen, items: kept).map { Section(screen: $0.key, items: $0.items) }
    }

    /// Items that are new or changed since `old`: they fade in with a coral edge.
    public static func changed(from old: SessionWork?, to new: SessionWork) -> Set<String> {
        guard let old else { return [] }
        let before = Dictionary(old.items.map { ($0.id, $0.updatedAt) }, uniquingKeysWith: { a, _ in a })
        return Set(new.items.filter { before[$0.id] != $0.updatedAt }.map(\.id))
    }

    /// The open items: open and in progress.
    public static func openCount(_ work: SessionWork?) -> Int {
        work?.items.filter { $0.status == .open || $0.status == .inProgress }.count ?? 0
    }

    /// The agent that is writing now, when the lock is held or a write is less than 30 s old.
    /// Its name as the person reads it, for example "Claude Code".
    public static func working(folder: URL, activity: AgentActivity.Session?, work: SessionWork?, now: Date = Date()) -> String? {
        let fm = FileManager.default
        func fresh(_ url: URL) -> Bool {
            guard let date = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return false }
            return now.timeIntervalSince(date) < freshSeconds
        }
        let writer = activity?.lastWrite
        let lastBy = work?.log.last?.by ?? work?.summary?.by ?? work?.items.max { $0.updatedAt < $1.updatedAt }?.createdBy
        // The person's own change is no agent at work.
        let name = writer?.client ?? lastBy
        if name == me { return nil }
        // A pass ends with its summary: once that is the last write, no agent is at work.
        if passEnded(writer: writer, work: work) { return nil }
        if let writer, now.timeIntervalSince(writer.at.date) < freshSeconds { return AgentLiveLine.label(client: writer.client) }
        if fresh(folder.appendingPathComponent(".work.lock")) || fresh(WorkStore.url(folder)) {
            if lastBy == me { return nil }
            return AgentLiveLine.label(client: name)
        }
        return nil
    }

    /// The tool that ends a pass of an agent.
    public static let endOfPass = "set_summary"

    /// True when the last write of an agent was the summary. Without an activity record, true when
    /// the summary is newer than every item and every log line of the file.
    public static func passEnded(writer: AgentActivity.Entry?, work: SessionWork?) -> Bool {
        if let writer { return writer.tool == endOfPass }
        guard let work, let summary = work.summary, summary.by != me else { return false }
        let last = (work.items.map(\.updatedAt) + work.log.map(\.at)).max()
        return last.map { summary.updatedAt >= $0 } ?? true
    }

    /// "Claude Code finished: 4 items, 1 open question". For the notification when a pass sets the summary.
    public static func finishedLine(_ work: SessionWork, agent: String?) -> String {
        let n = work.items.count
        let open = work.items.filter { $0.status == .open && !$0.notes.isEmpty }.count
        var line = "\(AgentLiveLine.label(client: agent)) finished: \(n) item\(n == 1 ? "" : "s")"
        if open > 0 { line += ", \(open) open question\(open == 1 ? "" : "s")" }
        return line
    }

    // MARK: Changes by the person

    public static func setStatus(_ status: SessionWork.Status, item id: String, in folder: URL, now: UTCStamp = .now()) throws -> SessionWork.Item {
        try WorkStore.change(id, statusChange(status), in: AgentSession(folder: folder), now: now)
    }

    /// A new status, set by the person.
    public static func statusChange(_ status: SessionWork.Status) -> WorkStore.ItemChange {
        var c = WorkStore.ItemChange()
        c.status = status
        c.by = me
        return c
    }

    public static func rename(item id: String, to title: String, in folder: URL, now: UTCStamp = .now()) throws -> SessionWork.Item {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw WorkStore.Failure.empty("title") }
        var c = WorkStore.ItemChange()
        c.title = t
        c.by = me
        return try WorkStore.change(id, c, in: AgentSession(folder: folder), now: now)
    }

    public static func addNote(_ text: String, item id: String, in folder: URL, now: UTCStamp = .now()) throws -> SessionWork.Item {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw WorkStore.Failure.empty("note") }
        var c = WorkStore.ItemChange()
        c.note = t
        c.by = me
        return try WorkStore.change(id, c, in: AgentSession(folder: folder), now: now)
    }

    /// The status as the person reads it.
    public static func label(_ s: SessionWork.Status) -> String {
        switch s {
        case .open: return "Open"
        case .inProgress: return "In progress"
        case .done: return "Done"
        case .wontDo: return "Won’t do"
        }
    }
}
