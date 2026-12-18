import AnnotateCore
import Observation
import SwiftUI

/// `work.json` of the open session, read again when it changes, and the person's own changes.
@MainActor
@Observable
final class WorkModel {
    let folder: URL
    let isDemo: Bool
    private(set) var work: SessionWork?
    /// Items that are new or changed since the last read. They fade in with a coral edge.
    private(set) var fresh: Set<String> = []
    /// "Claude Code", while an agent writes to this session.
    private(set) var working: String?
    var filter = WorkBoard.Filter()
    private(set) var lastError: String?

    @ObservationIgnored private var stamp: Date?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private let activity: AgentActivityLog

    init(folder: URL, isDemo: Bool, activity: AgentActivityLog = AgentActivityLog()) {
        self.folder = folder
        self.isDemo = isDemo
        self.activity = activity
        work = Self.read(folder)
        stamp = Self.modified(folder)
    }

    /// The Work tab shows for the demo, and for a session that an agent worked on.
    var isShown: Bool { isDemo || work != nil }

    var hasWork: Bool {
        guard let work else { return false }
        return !work.items.isEmpty || work.summary != nil || !work.log.isEmpty
    }

    var sections: [WorkBoard.Section] { work.map { WorkBoard.sections($0, filter: filter) } ?? [] }
    var openCount: Int { WorkBoard.openCount(work) }

    nonisolated static func read(_ folder: URL) -> SessionWork? {
        guard let data = try? Data(contentsOf: WorkStore.url(folder)) else { return nil }
        return try? AnnotateJSON.decoder().decode(SessionWork.self, from: data)
    }

    nonisolated static func modified(_ folder: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: WorkStore.url(folder).path))?[.modificationDate] as? Date
    }

    /// Looks at the file once a second while the session is open. A read happens only when it changed.
    func watch() {
        guard watchTask == nil else { return }
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        watchTask?.cancel()
        watchTask = nil
    }

    func check() async {
        let folder = self.folder, activity = self.activity, known = stamp
        let (now, next, who) = await Task.detached(priority: .utility) { () -> (Date?, SessionWork?, String?) in
            let now = Self.modified(folder)
            let next = now != known ? Self.read(folder) : nil
            let session = activity.load().sessions[folder.lastPathComponent]
            return (now, next, WorkBoard.working(folder: folder, activity: session, work: next ?? Self.read(folder)))
        }.value
        if who != working { working = who }
        // A save of the person runs, or one ended during this read: the end of the save shows the file.
        guard now != stamp, pending == 0, known == stamp else { return }
        stamp = now
        let changed = WorkBoard.changed(from: work, to: next ?? SessionWork(session: folder.lastPathComponent))
        announceIfFinished(before: work, after: next)
        withAnimation(.easeOut(duration: 0.2)) {
            work = next
            fresh = changed
        }
        if !changed.isEmpty {
            try? await Task.sleep(for: .seconds(2.4))
            withAnimation(.easeOut(duration: 0.4)) { fresh.subtract(changed) }
        }
    }

    /// "Claude Code finished: 4 items, 1 open question", when an agent sets a new summary: the end of a pass.
    private func announceIfFinished(before: SessionWork?, after: SessionWork?) {
        guard let after, let summary = after.summary, summary != before?.summary, summary.by != WorkBoard.me else { return }
        // init reads the file, so a summary that was there at open never counts as new.
        let open = after.items.filter { $0.status == .open && !$0.notes.isEmpty }.count
        let notice = Notices.agentFinished(agent: AgentLiveLine.label(client: summary.by), items: after.items.count,
                                           openQuestions: open, session: folder.lastPathComponent)
        NoticeCenter.shared.announce(notice, folder: folder)
    }

    // MARK: Changes by the person

    /// The new status shows at once. The save to `work.json` runs after it, off the main thread.
    func setStatus(_ status: SessionWork.Status, _ id: String) {
        // One time for both, so the file matches what shows and no second draw follows the save.
        let now = UTCStamp.now()
        if var next = work, (try? WorkStore.apply(id, WorkBoard.statusChange(status), to: &next, now: now)) != nil {
            withAnimation(.easeOut(duration: 0.15)) { work = next }
        }
        change { try WorkBoard.setStatus(status, item: id, in: $0, now: now) }
    }
    func rename(_ id: String, _ title: String) { change { try WorkBoard.rename(item: id, to: title, in: $0) } }

    // MARK: Follow-ups of the summary

    /// Lines that the person just settled or opened again, by their text. They show at once,
    /// before the save ends.
    private(set) var settling: [String: SessionWork.Status] = [:]

    /// The follow-ups of the summary with what `work.json` says of each, and the person's own
    /// click on top while its save runs.
    func followUps(of insights: SessionInsights?) -> [FollowUp] {
        let ups = (work ?? SessionWork(session: folder.lastPathComponent)).followUps(of: insights)
        guard !settling.isEmpty else { return ups }
        return ups.map { up in
            guard let status = settling[up.text], status != up.status else { return up }
            var next = up
            next.status = status
            next.by = WorkBoard.me
            return next
        }
    }

    /// The person settles a line of the summary, or opens it again. The line gets its action
    /// item at the first click, so that an agent sees the same state.
    func setFollowUp(_ up: FollowUp, to status: SessionWork.Status) {
        settling[up.text] = status
        let text = up.text
        change { folder in
            let session = try AgentSession(folder: folder)
            let item = try WorkStore.adopt(followUp: text, by: WorkBoard.me, in: session)
            return try WorkStore.change(item.id, WorkBoard.statusChange(status), in: session)
        }
    }
    func addNote(_ id: String, _ text: String) { change { try WorkBoard.addNote(text, item: id, in: $0) } }

    /// Waits until every change of the person is in the file.
    func saved() async { await saving?.value }

    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Saves that have not ended. While one waits, the file is behind the screen and does not show.
    @ObservationIgnored private var pending = 0

    /// Saves one change after the one before it, then shows the file as it is. A failed save
    /// puts back what the file says.
    private func change(_ body: @escaping @Sendable (URL) throws -> SessionWork.Item) {
        let folder = self.folder, before = saving
        lastError = nil
        pending += 1
        saving = Task {
            await before?.value
            let (failure, next, stamp) = await Task.detached(priority: .userInitiated) { () -> (String?, SessionWork?, Date?) in
                var failure: String?
                do { _ = try body(folder) } catch { failure = (error as? WorkStore.Failure)?.description ?? error.localizedDescription }
                return (failure, Self.read(folder), Self.modified(folder))
            }.value
            pending -= 1
            lastError = failure ?? lastError
            self.stamp = stamp
            // Only after the last save: an earlier file lacks the later changes, and they would go back for a moment.
            guard pending == 0 else { return }
            if next != work { withAnimation(.easeOut(duration: 0.15)) { work = next } }
            if !settling.isEmpty { settling = [:] }
        }
    }
}

/// The Work tab: the summary, the action items by screen, and the work log.
struct WorkPanel: View {
    let model: WorkModel
    let review: ReviewModel
    let state: SessionsState

    private var work: WorkModel { model }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                top
                if work.hasWork { items } else { empty }
                if let error = work.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Palette.coralText)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { work.watch() }
    }

    @ViewBuilder private var top: some View {
        if review.entry.isDemo == true, !state.demo.showGuide {
            Button { state.demo.showGuide = true } label: { Label("Agent guide", systemImage: "wand.and.stars") }
                .buttonStyle(QuietButton())
        }
        if let line = work.working {
            LiveLine(text: "\(line) is working\u{2026}")
        }
    }

    @ViewBuilder private var items: some View {
        if let summary = work.work?.summary { SummaryCard(summary: summary) }
        filters
        ForEach(work.sections) { section in
            WorkSectionView(section: section, panel: self)
        }
        if work.sections.isEmpty && !(work.work?.items.isEmpty ?? true) {
            Text("No item fits the filter.").font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary)
        }
        if let log = work.work?.log, !log.isEmpty { WorkLog(log: log) }
    }

    fileprivate func row(_ item: SessionWork.Item) -> some View {
        WorkItemRow(item: item, marker: marker(item), fresh: work.fresh.contains(item.id), work: work) { seek(item) }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "checklist").font(.system(size: 22, weight: .light)).foregroundStyle(Palette.textTertiary).accessibilityHidden(true)
            Text("No work yet").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
            Text("When an agent reviews this session, its summary, action items and log show here as it writes.")
                .font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            if review.entry.isDemo != true {
                Button("Copy a prompt for your agent") {
                    copyToClipboard(AgentGuide.reviewPrompt(session: review.entry.id))
                    state.say("Copied the prompt")
                }
                .buttonStyle(QuietButton())
            }
        }
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
    }

    private var filters: some View {
        FlowLayout(spacing: 6) {
            chip("All", on: work.filter.status == nil) { work.filter.status = nil }
            ForEach(SessionWork.Status.allCases, id: \.self) { s in
                chip(WorkBoard.label(s), on: work.filter.status == s) { work.filter.status = work.filter.status == s ? nil : s }
            }
            ForEach(work.work?.themes ?? [], id: \.self) { t in
                chip("#" + t, on: work.filter.theme == t) { work.filter.theme = work.filter.theme == t ? nil : t }
            }
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Chip(text: title, strong: on) }
            .buttonStyle(PressStyle())
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func marker(_ item: SessionWork.Item) -> SessionReview.Marker? {
        guard let id = item.moment else { return nil }
        return review.review.markers.first { $0.moment.id == id }
    }

    private func seek(_ item: SessionWork.Item) {
        if let m = marker(item) { review.show(m) } else if let ms = item.videoOffsetMs { review.seek(toMs: ms) }
    }
}

private struct WorkSectionView: View {
    let section: WorkBoard.Section
    let panel: WorkPanel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(section.screen)
            ForEach(section.items) { item in panel.row(item) }
        }
    }
}

private struct SummaryCard: View {
    let summary: SessionWork.Summary

    var body: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle("Summary")
                Text(summary.text).font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Palette.text)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text("By \(workAuthor(summary.by)) · \(summary.updatedAt.date.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
            }
        }
    }
}

/// One action item: status chip, title, owner, themes, the moment, notes and history.
struct WorkItemRow: View {
    let item: SessionWork.Item
    let marker: SessionReview.Marker?
    let fresh: Bool
    let work: WorkModel
    let onSeek: () -> Void
    @State private var editing = false
    @State private var title = ""
    @State private var noting = false
    @State private var note = ""
    @State private var expanded = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            thumb
            VStack(alignment: .leading, spacing: 5) {
                titleRow
                if let detail = item.detail {
                    Text(detail).font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).lineLimit(expanded ? nil : 3)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                meta
                if expanded { notes }
                if noting { noteField }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(fresh ? Palette.coral : Palette.hairline, lineWidth: fresh ? 2 : 1))
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.id), \(item.title), \(WorkBoard.label(item.status))")
    }

    @ViewBuilder private var thumb: some View {
        if let marker {
            Button(action: onSeek) {
                Thumbnail(url: marker.screenshot).frame(width: 64, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(alignment: .topLeading) { MomentBadge(number: marker.number) }
            }
            .buttonStyle(PressStyle())
            .help("Go to moment \(marker.number)")
            .accessibilityLabel("Go to moment \(marker.number)")
        }
    }

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(item.id).font(.system(size: 11, weight: .bold).monospacedDigit()).foregroundStyle(Palette.textTertiary)
            if editing {
                TextField("Title", text: $title).textFieldStyle(.plain).font(.system(size: 13, weight: .semibold))
                    .focused($focused)
                    .onSubmit { work.rename(item.id, title); editing = false }
                    .onExitCommand { editing = false }
            } else {
                Text(item.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    .strikethrough(isClosed, color: Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture(count: 2) { startEditing() }
            }
            Spacer(minLength: 4)
            StatusMenu(status: item.status) { work.setStatus($0, item.id) }
        }
    }

    private var isClosed: Bool { item.status == .done || item.status == .wontDo }

    private var notes: some View {
        ForEach(Array(item.notes.enumerated()), id: \.offset) { _, n in
            Text(workAuthor(n.by) + ": " + n.text).font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var noteField: some View {
        HStack(spacing: 6) {
            TextField("Add a note", text: $note).textFieldStyle(.roundedBorder).font(.system(size: 12.5))
                .onSubmit { save() }
            Button("Add") { save() }.buttonStyle(QuietButton()).disabled(note.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    @ViewBuilder private var menu: some View {
        Button("Rename") { startEditing() }
        Button("Add a note") { noting = true }
        Divider()
        ForEach(SessionWork.Status.allCases, id: \.self) { s in Button(WorkBoard.label(s)) { work.setStatus(s, item.id) } }
    }

    private func startEditing() {
        title = item.title
        editing = true
        focused = true
    }

    private var meta: some View {
        FlowLayout(spacing: 6) {
            if let owner = item.owner { Chip(text: owner, strong: false) }
            ForEach(item.themes, id: \.self) { Chip(text: "#" + $0, strong: false) }
            if !item.notes.isEmpty {
                Button { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } } label: {
                    Chip(text: "\(item.notes.count) note\(item.notes.count == 1 ? "" : "s")", strong: expanded)
                }
                .buttonStyle(PressStyle())
            }
            Button { noting.toggle() } label: { Chip(text: "+ Note", strong: false) }.buttonStyle(PressStyle())
                .accessibilityLabel("Add a note to \(item.id)")
        }
    }

    private func save() {
        work.addNote(item.id, note)
        note = ""
        noting = false
        expanded = true
    }
}

private struct MomentBadge: View {
    let number: Int

    var body: some View {
        Text("\(number)").font(.system(size: 9, weight: .bold)).foregroundStyle(BrandTokens.onCoral)
            .frame(width: 14, height: 14).background(Circle().fill(Palette.coral)).padding(3)
    }
}

/// The status of an item as a chip that opens a menu.
struct StatusMenu: View {
    let status: SessionWork.Status
    let set: (SessionWork.Status) -> Void

    var body: some View {
        Menu {
            ForEach(SessionWork.Status.allCases, id: \.self) { s in Button(WorkBoard.label(s)) { set(s) } }
        } label: {
            Text(WorkBoard.label(status)).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(status == .open ? Palette.coralText : status == .done ? Palette.others : Palette.textSecondary)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .padding(.horizontal, 8).frame(height: 22)
        .background(Capsule().fill(Palette.raised))
        .accessibilityLabel("Status: \(WorkBoard.label(status))")
    }
}

/// The work log as a timeline: who, when, what.
private struct WorkLog: View {
    let log: [SessionWork.LogEntry]

    /// "Claude Code · 4:02 PM · A1, A3"
    static func byline(_ e: SessionWork.LogEntry) -> String {
        var parts = [workAuthor(e.by), e.at.date.formatted(date: .omitted, time: .shortened)]
        if !e.items.isEmpty { parts.append(e.items.joined(separator: ", ")) }
        return parts.joined(separator: " \u{B7} ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Work log")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(log.reversed().enumerated()), id: \.offset) { _, e in
                    HStack(alignment: .top, spacing: 10) {
                        Circle().fill(e.kind == .fix ? Palette.others : Palette.coral).frame(width: 7, height: 7).padding(.top, 5)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.text).font(.system(size: 12.5)).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                                Text(Self.byline(e)).font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
                            }
                            .accessibilityElement(children: .combine)
                            // The link of a fix: a commit, a pull request or a ticket.
                            if let link = e.link, !link.isEmpty { FixLinkChip(link: link).padding(.top, 2) }
                        }
                    }
                    .padding(.vertical, 5)
                }
            }
        }
    }
}

/// Who wrote a part of the work: "You" for the person, else the agent's name.
func workAuthor(_ by: String?) -> String {
    by == WorkBoard.me ? "You" : AgentLiveLine.label(client: by)
}
