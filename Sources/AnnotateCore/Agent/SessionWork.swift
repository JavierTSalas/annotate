import Foundation

/// `work.json`: what agents found and did for one session.
///
/// Agents write it through the MCP server or the `annotate work` commands.
/// Annotate itself never writes it during a meeting, so it cannot conflict
/// with the recorder. `WORK.md` is the same content as text.
public struct SessionWork: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable, CaseIterable {
        case open
        case inProgress = "in_progress"
        case done
        case wontDo = "wont_do"
    }

    /// Where on screen an item was seen. Every field is optional.
    public struct Screen: Codable, Sendable, Equatable {
        /// The app, for example `Google Chrome` or `Figma`.
        public var app: String?
        /// For example `com.google.Chrome`.
        public var bundleId: String?
        /// The window or tab title.
        public var window: String?
        public var url: String?
        /// A short name for the screen, for example `Billing settings`. Items group by it.
        public var name: String?

        public init(app: String? = nil, bundleId: String? = nil, window: String? = nil, url: String? = nil, name: String? = nil) {
            self.app = app
            self.bundleId = bundleId
            self.window = window
            self.url = url
            self.name = name
        }

        public var isEmpty: Bool { app == nil && bundleId == nil && window == nil && url == nil && name == nil }

        /// The screen Annotate recorded, with no name.
        public init(_ context: ScreenContext) {
            self.init(app: context.app, bundleId: context.bundleId, window: context.window, url: context.url)
        }

        /// The key that groups items by screen: name, else URL without query, else app and window.
        public var groupKey: String {
            if let name, !name.isEmpty { return name }
            if let url, !url.isEmpty { return String(url.split(separator: "?").first ?? Substring(url)) }
            let parts = [app, window].compactMap { $0 }.filter { !$0.isEmpty }
            return parts.isEmpty ? "Unknown screen" : parts.joined(separator: " · ")
        }
    }

    public struct Note: Codable, Sendable, Equatable {
        public var at: UTCStamp
        public var by: String?
        public var text: String
    }

    public struct Item: Codable, Sendable, Equatable, Identifiable {
        /// `A1`, `A2`, … in order of creation.
        public var id: String
        public var title: String
        public var detail: String?
        public var status: Status
        /// When it happened in the meeting.
        public var at: UTCStamp
        /// `at` minus the start of the recording that covers it.
        public var videoOffsetMs: Int64?
        public var recording: String?
        /// The moment it came from, when there is one.
        public var moment: String?
        /// Screenshot path inside the session folder.
        public var screenshot: String?
        public var screen: Screen?
        /// Free tags to group and theme by, lowercase, for example `billing`, `copy`, `bug`.
        public var themes: [String]
        public var priority: String?
        public var owner: String?
        public var createdAt: UTCStamp
        public var updatedAt: UTCStamp
        public var createdBy: String?
        /// Status changes and remarks, oldest first.
        public var notes: [Note]
        /// The follow-up of the summary that this item tracks, word for word. Nil for an item
        /// that an agent or the person added. See `followUps(of:)`.
        public var followUp: String?
    }

    public struct LogEntry: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable, CaseIterable {
            /// Work started or done, for example "Reviewed the billing screens".
            case workedOn = "worked_on"
            /// A change that fixes something, for example a commit or a PR.
            case fix
            /// Anything else worth keeping.
            case note
        }
        public var at: UTCStamp
        public var by: String?
        public var kind: Kind
        public var text: String
        /// Item ids this entry is about.
        public var items: [String]
        /// A link to the change: PR, commit, ticket.
        public var link: String?
    }

    public struct Summary: Codable, Sendable, Equatable {
        public var text: String
        public var updatedAt: UTCStamp
        public var by: String?
    }

    public var schemaVersion = 1
    public var session: String
    public var summary: Summary?
    public var items: [Item] = []
    public var log: [LogEntry] = []

    public init(session: String) { self.session = session }

    public static let fileName = "work.json"
    public static let markdownName = "WORK.md"

    // MARK: Queries

    public struct Counts: Codable, Sendable, Equatable {
        public var open = 0, inProgress = 0, done = 0, wontDo = 0
        public var total: Int { open + inProgress + done + wontDo }
    }

    public var counts: Counts {
        var c = Counts()
        for i in items {
            switch i.status {
            case .open: c.open += 1
            case .inProgress: c.inProgress += 1
            case .done: c.done += 1
            case .wontDo: c.wontDo += 1
            }
        }
        return c
    }

    public enum Grouping: String, Sendable, CaseIterable {
        case screen, theme, status, minute
    }

    /// Items grouped and ordered by time inside each group. An item with
    /// several themes appears in each of them.
    public func grouped(by g: Grouping, items subset: [Item]? = nil) -> [(key: String, items: [Item])] {
        let list = (subset ?? items).sorted { ($0.at, $0.id) < ($1.at, $1.id) }
        var order: [String] = []
        var groups: [String: [Item]] = [:]
        func add(_ key: String, _ item: Item) {
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        for item in list {
            switch g {
            case .screen: add(item.screen?.groupKey ?? "Unknown screen", item)
            case .status: add(item.status.rawValue, item)
            case .minute: add(String(item.at.rfc3339.dropFirst(11).prefix(5)) + "Z", item)
            case .theme:
                if item.themes.isEmpty { add("untagged", item) }
                item.themes.forEach { add($0, item) }
            }
        }
        if g == .status {
            order = Status.allCases.map(\.rawValue).filter { groups[$0] != nil }
        }
        return order.map { ($0, groups[$0]!) }
    }

    public var themes: [String] { Array(Set(items.flatMap(\.themes))).sorted() }

    static func cleanThemes(_ themes: [String]) -> [String] {
        var seen = Set<String>()
        return themes.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// Reads and changes `work.json` with a lock, so two agents can write to one session.
public enum WorkStore {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case noItem(String)
        /// A follow-up id or text that the summary does not have, with the ids that it has.
        case noFollowUp(String, have: [String])
        case empty(String)
        case locked

        public var description: String {
            switch self {
            case .noItem(let id): return "No action item \(id). Use list_action_items."
            case .noFollowUp(let id, let have):
                return "No follow-up \(id) in the summary of this session. "
                    + (have.isEmpty ? "The summary has no follow-ups." : "It has \(have.joined(separator: ", ")). Use list_action_items.")
            case .empty(let field): return "\(field) must not be empty."
            case .locked: return "Another writer holds work.json. Try again."
            }
        }
    }

    public static func url(_ folder: URL) -> URL { folder.appendingPathComponent(SessionWork.fileName) }

    public static func load(_ s: AgentSession) -> SessionWork {
        guard let data = try? Data(contentsOf: url(s.folder)),
              let work = try? AnnotateJSON.decoder().decode(SessionWork.self, from: data) else {
            return SessionWork(session: s.manifest.id)
        }
        return work
    }

    /// Loads, changes and saves under a lock file. Writes `WORK.md` too.
    @discardableResult
    public static func update<T>(_ s: AgentSession, _ change: (inout SessionWork) throws -> T) throws -> (SessionWork, T) {
        let lock = s.folder.appendingPathComponent(".work.lock")
        guard acquireLock(lock) else { throw Failure.locked }
        defer { try? FileManager.default.removeItem(at: lock) }
        var work = load(s)
        let result = try change(&work)
        try AnnotateJSON.encoder().encode(work).write(to: url(s.folder), options: .atomic)
        try Data(WorkMarkdown.render(work, session: s).utf8)
            .write(to: s.folder.appendingPathComponent(SessionWork.markdownName), options: .atomic)
        return (work, result)
    }

    /// Creates the lock file exclusively. A lock older than 10 s is stale and is removed.
    private static func acquireLock(_ lock: URL) -> Bool {
        for _ in 0..<100 {
            let fd = open(lock.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if fd >= 0 {
                close(fd)
                return true
            }
            if let made = (try? FileManager.default.attributesOfItem(atPath: lock.path))?[.modificationDate] as? Date,
               Date().timeIntervalSince(made) > 10 {
                try? FileManager.default.removeItem(at: lock)
                continue
            }
            usleep(20_000)
        }
        return false
    }

    // MARK: Changes

    public struct NewItem: Sendable {
        public var title: String
        public var detail: String?
        public var at: UTCStamp?
        public var moment: String?
        public var screen: SessionWork.Screen?
        public var themes: [String] = []
        public var status: SessionWork.Status = .open
        public var priority: String?
        public var owner: String?
        public var by: String?
        public init(title: String) { self.title = title }
    }

    /// Adds an item. A moment gives the time and the screenshot when `at` is absent.
    public static func add(_ new: NewItem, to s: AgentSession, now: UTCStamp = .now()) throws -> SessionWork.Item {
        let title = new.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw Failure.empty("title") }
        let moment = try new.moment.map { try s.moment($0) }
        guard let at = new.at ?? moment?.endedAt else { throw Failure.empty("at or moment") }
        let video = s.videoPosition(of: at)
        return try update(s) { w -> SessionWork.Item in
            let item = SessionWork.Item(
                id: "A\((w.items.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1)",
                title: title, detail: new.detail, status: new.status, at: at,
                videoOffsetMs: video?.offsetMs, recording: video?.file,
                moment: moment?.id, screenshot: moment.flatMap { $0.screenshot },
                screen: WorkStore.screen(given: new.screen, recorded: s.screen(at: at)),
                themes: SessionWork.cleanThemes(new.themes), priority: new.priority, owner: new.owner,
                createdAt: now, updatedAt: now, createdBy: new.by, notes: [])
            w.items.append(item)
            return item
        }.1
    }

    /// The screen of a new item: the fields the agent gave, and the recorded
    /// screen for every field it left out.
    static func screen(given: SessionWork.Screen?, recorded: ScreenContext?) -> SessionWork.Screen? {
        var out = given ?? .init()
        if let r = recorded {
            out.app = out.app ?? r.app
            out.bundleId = out.bundleId ?? r.bundleId
            out.window = out.window ?? r.window
            out.url = out.url ?? r.url
        }
        return out.isEmpty ? nil : out
    }

    public struct ItemChange: Sendable {
        public var status: SessionWork.Status?
        public var title: String?
        public var detail: String?
        public var screen: SessionWork.Screen?
        public var themes: [String]?
        public var addThemes: [String] = []
        public var priority: String?
        public var owner: String?
        public var note: String?
        public var by: String?
        public init() {}
    }

    public static func change(_ id: String, _ c: ItemChange, in s: AgentSession, now: UTCStamp = .now()) throws -> SessionWork.Item {
        try update(s) { w in try apply(id, c, to: &w, now: now) }.1
    }

    /// A change to an item and, with a link, the fix in the work log, in one write.
    /// The text of the fix is the note of the change, else the title of the item.
    public static func change(_ id: String, _ c: ItemChange, fix link: String?, in s: AgentSession,
                              now: UTCStamp = .now()) throws -> (item: SessionWork.Item, fix: SessionWork.LogEntry?) {
        try update(s) { w -> (item: SessionWork.Item, fix: SessionWork.LogEntry?) in
            let item = try apply(id, c, to: &w, now: now)
            guard let link = link?.trimmingCharacters(in: .whitespacesAndNewlines), !link.isEmpty else { return (item, nil) }
            let note = c.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let entry = SessionWork.LogEntry(at: now, by: c.by, kind: .fix, text: note.isEmpty ? item.title : note,
                                             items: [item.id], link: link)
            w.log.append(entry)
            return (item, entry)
        }.1
    }

    /// The change of `change` on work in memory, with no read or write of a file. The app shows
    /// the person's own change with it before the save ends.
    @discardableResult
    public static func apply(_ id: String, _ c: ItemChange, to w: inout SessionWork, now: UTCStamp = .now()) throws -> SessionWork.Item {
        guard let i = w.items.firstIndex(where: { $0.id.lowercased() == id.lowercased() }) else { throw Failure.noItem(id) }
        var item = w.items[i]
        var remarks: [String] = []
        if let st = c.status, st != item.status {
            remarks.append("Status \(item.status.rawValue) → \(st.rawValue).")
            item.status = st
        }
        if let t = c.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { item.title = t }
        if let d = c.detail { item.detail = d.isEmpty ? nil : d }
        if let sc = c.screen {
            var merged = item.screen ?? .init()
            if let v = sc.app { merged.app = v.isEmpty ? nil : v }
            if let v = sc.window { merged.window = v.isEmpty ? nil : v }
            if let v = sc.url { merged.url = v.isEmpty ? nil : v }
            if let v = sc.name { merged.name = v.isEmpty ? nil : v }
            item.screen = merged.isEmpty ? nil : merged
        }
        if let th = c.themes { item.themes = SessionWork.cleanThemes(th) }
        item.themes = SessionWork.cleanThemes(item.themes + c.addThemes)
        if let p = c.priority { item.priority = p.isEmpty ? nil : p }
        if let o = c.owner { item.owner = o.isEmpty ? nil : o }
        if let n = c.note?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { remarks.append(n) }
        if !remarks.isEmpty { item.notes.append(.init(at: now, by: c.by, text: remarks.joined(separator: " "))) }
        item.updatedAt = now
        w.items[i] = item
        return item
    }

    public static func log(_ kind: SessionWork.LogEntry.Kind, _ text: String, items: [String] = [], link: String? = nil,
                           by: String? = nil, in s: AgentSession, now: UTCStamp = .now()) throws -> SessionWork.LogEntry {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw Failure.empty("text") }
        return try update(s) { w -> SessionWork.LogEntry in
            let ids = try items.map { id -> String in
                guard let item = w.items.first(where: { $0.id.lowercased() == id.lowercased() }) else { throw Failure.noItem(id) }
                return item.id
            }
            let entry = SessionWork.LogEntry(at: now, by: by, kind: kind, text: t, items: ids, link: link?.isEmpty == true ? nil : link)
            w.log.append(entry)
            return entry
        }.1
    }

    public static func setSummary(_ text: String, by: String? = nil, in s: AgentSession, now: UTCStamp = .now()) throws -> SessionWork.Summary {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw Failure.empty("text") }
        return try update(s) { w -> SessionWork.Summary in
            let summary = SessionWork.Summary(text: t, updatedAt: now, by: by)
            w.summary = summary
            return summary
        }.1
    }
}
