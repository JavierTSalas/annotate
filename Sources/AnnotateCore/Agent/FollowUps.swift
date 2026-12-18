import Foundation

/// A follow-up of the summary of a session, and what became of it.
///
/// The summary (`insights.json`) lists follow-ups as plain lines. Work on them is in
/// `work.json`: an action item with `followUp` set to the line tracks it. So the app
/// and an agent see one state: open, or done with the link of the fix.
public struct FollowUp: Codable, Sendable, Equatable, Identifiable {
    /// `F1`, `F2`, … by its place in the summary while no action item tracks it.
    /// After that, the id of its action item, for example `A1`.
    public var id: String
    /// The line of the summary.
    public var text: String
    public var status: SessionWork.Status
    /// The action item that tracks it. Nil while it is only a line of the summary.
    public var item: String?
    /// The newest link of a fix for it: a commit, a pull request or a ticket.
    public var link: String?
    /// The newest remark on it, for example what the fix was.
    public var note: String?
    /// Who changed it last, for example `claude-code`.
    public var by: String?

    public init(id: String, text: String, status: SessionWork.Status = .open, item: String? = nil,
                link: String? = nil, note: String? = nil, by: String? = nil) {
        self.id = id
        self.text = text
        self.status = status
        self.item = item
        self.link = link
        self.note = note
        self.by = by
    }

    /// Done, or decided against: nothing is left to do.
    public var isSettled: Bool { status == .done || status == .wontDo }

    /// Two lines are the same follow-up when they differ only in case and spaces.
    static func key(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The place in the summary that an id like `F2` names, from 0. Nil for another text.
    static func index(ofID id: String) -> Int? {
        let t = id.trimmingCharacters(in: .whitespaces)
        guard let first = t.first, first == "F" || first == "f", let n = Int(t.dropFirst()), n >= 1 else { return nil }
        return n - 1
    }

    /// The line for an agent: `[ ] **F1** Fix the ink` or `[x] **A1** Fix the ink · done · <link>`.
    public var line: String {
        var out = "\(WorkMarkdown.box[status]!) **\(id)** \(text)"
        if item != nil { out += " · \(status.rawValue)" }
        if let link { out += " · <\(link)>" }
        return out
    }
}

public extension SessionWork {
    /// The newest fix in the work log for an item.
    func fix(for id: String) -> LogEntry? {
        log.last { $0.kind == .fix && $0.items.contains(id) }
    }

    /// The item that tracks a line of the summary.
    func item(forFollowUp text: String) -> Item? {
        let key = FollowUp.key(text)
        return items.first { $0.followUp.map(FollowUp.key) == key }
    }

    /// The follow-ups of the summary in its order, each with the state of its action item.
    /// A line with no item is open and has the id `F` and its place.
    func followUps(of insights: SessionInsights?) -> [FollowUp] {
        guard let lines = insights?.actionItems else { return [] }
        return lines.enumerated().map { index, text in
            guard let item = item(forFollowUp: text) else { return FollowUp(id: "F\(index + 1)", text: text) }
            let fix = fix(for: item.id)
            // The remark of a status change starts with "Status open → done."; the words after it are the note.
            let remark = item.notes.last.map { n -> String in
                guard n.text.hasPrefix("Status "), let end = n.text.firstIndex(of: ".") else { return n.text }
                return String(n.text[n.text.index(after: end)...]).trimmingCharacters(in: .whitespaces)
            }
            let note = [remark, fix?.text].compactMap { $0 }.first { !$0.isEmpty }
            return FollowUp(id: item.id, text: text, status: item.status, item: item.id, link: fix?.link,
                            note: note, by: fix?.by ?? item.notes.last?.by ?? item.createdBy)
        }
    }
}

public extension WorkStore {
    /// The name of the screen group of an item that came from the summary.
    static let summaryScreen = "From the summary"

    /// The id of an action item for the id that an agent or a command gave. `F1` names a follow-up
    /// of the summary: it gets its action item at the first use, and the same one after that.
    /// Another id comes back as it is.
    static func itemID(_ given: String, by: String? = nil, in s: AgentSession, now: UTCStamp = .now()) throws -> String {
        guard FollowUp.index(ofID: given) != nil else { return given }
        return try adopt(followUp: given, by: by, in: s, now: now).id
    }

    /// The action item of a follow-up of the summary. It makes the item at the first call, and
    /// gives the same one after that. `ref` is `F1`, the line itself, or the id of its item.
    @discardableResult
    static func adopt(followUp ref: String, by: String? = nil, in s: AgentSession, now: UTCStamp = .now()) throws -> SessionWork.Item {
        let lines = SessionInsights.load(folder: s.folder)?.actionItems ?? []
        let have = lines.indices.map { "F\($0 + 1)" }
        let text: String
        if let index = FollowUp.index(ofID: ref) {
            guard lines.indices.contains(index) else { throw Failure.noFollowUp(ref.trimmingCharacters(in: .whitespaces).uppercased(), have: have) }
            text = lines[index]
        } else if let line = lines.first(where: { FollowUp.key($0) == FollowUp.key(ref) }) {
            text = line
        } else if let item = load(s).items.first(where: { $0.id.lowercased() == ref.lowercased() && $0.followUp != nil }) {
            return item
        } else {
            throw Failure.noFollowUp(ref, have: have)
        }
        let at = s.manifest.startedAt
        let video = s.videoPosition(of: at)
        return try update(s) { w -> SessionWork.Item in
            if let item = w.item(forFollowUp: text) { return item }
            let item = SessionWork.Item(
                id: "A\((w.items.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1)",
                title: text, detail: nil, status: .open, at: at,
                videoOffsetMs: video?.offsetMs, recording: video?.file, moment: nil, screenshot: nil,
                screen: .init(name: summaryScreen), themes: [], priority: nil, owner: nil,
                createdAt: now, updatedAt: now, createdBy: by, notes: [], followUp: text)
            w.items.append(item)
            return item
        }.1
    }
}
