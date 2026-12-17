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
        guard now != stamp else { return }
        stamp = now
        let changed = WorkBoard.changed(from: work, to: next ?? SessionWork(session: folder.lastPathComponent))
        withAnimation(.easeOut(duration: 0.2)) {
            work = next
            fresh = changed
        }
        if !changed.isEmpty {
            try? await Task.sleep(for: .seconds(2.4))
            withAnimation(.easeOut(duration: 0.4)) { fresh.subtract(changed) }
        }
    }

    // MARK: Changes by the person

    func setStatus(_ status: SessionWork.Status, _ id: String) { change { try WorkBoard.setStatus(status, item: id, in: $0) } }
    func rename(_ id: String, _ title: String) { change { try WorkBoard.rename(item: id, to: title, in: $0) } }
    func addNote(_ id: String, _ text: String) { change { try WorkBoard.addNote(text, item: id, in: $0) } }

    private func change(_ body: @escaping @Sendable (URL) throws -> SessionWork.Item) {
        let folder = self.folder
        lastError = nil
        Task {
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                do { _ = try body(folder); return nil } catch { return (error as? WorkStore.Failure)?.description ?? error.localizedDescription }
            }.value
            lastError = failure
            // The person's change shows at once: no wait for the next look at the file.
            let next = await Task.detached(priority: .userInitiated) { Self.read(folder) }.value
            stamp = Self.modified(folder)
            withAnimation(.easeOut(duration: 0.15)) { work = next }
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
                if review.entry.isDemo == true, !state.demo.showGuide {
                    Button { state.demo.showGuide = true } label: { Label("Agent guide", systemImage: "wand.and.stars") }
                        .buttonStyle(QuietButton())
                }
                if let line = work.working {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("\(line) is working…").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.text)
                    }
                    .accessibilityElement(children: .combine)
                }
                if !work.hasWork {
                    empty
                } else {
                    if let summary = work.work?.summary { SummaryCard(summary: summary) }
                    filters
                    ForEach(work.sections) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            SectionTitle(section.screen)
                            ForEach(section.items) { item in
                                WorkItemRow(item: item, marker: marker(item), fresh: work.fresh.contains(item.id), work: work) {
                                    seek(item)
                                }
                            }
                        }
                    }
                    if work.sections.isEmpty && !(work.work?.items.isEmpty ?? true) {
                        Text("No item fits the filter.").font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary)
                    }
                    if let log = work.work?.log, !log.isEmpty { WorkLog(log: log) }
                }
                if let error = work.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Palette.coralText)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { work.watch() }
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

private struct SummaryCard: View {
    let summary: SessionWork.Summary

    var body: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle("Summary")
                Text(summary.text).font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Palette.text)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text("By \(AgentLiveLine.label(client: summary.by)) · \(summary.updatedAt.date.formatted(date: .omitted, time: .shortened))")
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
            if let marker {
                Button(action: onSeek) {
                    Thumbnail(url: marker.screenshot).frame(width: 64, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(alignment: .topLeading) {
                            Text("\(marker.number)").font(.system(size: 9, weight: .bold)).foregroundStyle(BrandTokens.onCoral)
                                .frame(width: 14, height: 14).background(Circle().fill(Palette.coral)).padding(3)
                        }
                }
                .buttonStyle(PressStyle())
                .help("Go to moment \(marker.number)")
                .accessibilityLabel("Go to moment \(marker.number)")
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.id).font(.system(size: 11, weight: .bold).monospacedDigit()).foregroundStyle(Palette.textTertiary)
                    if editing {
                        TextField("Title", text: $title).textFieldStyle(.plain).font(.system(size: 13, weight: .semibold))
                            .focused($focused)
                            .onSubmit { work.rename(item.id, title); editing = false }
                            .onExitCommand { editing = false }
                    } else {
                        Text(item.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                            .strikethrough(item.status == .done || item.status == .wontDo, color: Palette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .onTapGesture(count: 2) { title = item.title; editing = true; focused = true }
                    }
                    Spacer(minLength: 4)
                    StatusMenu(status: item.status) { work.setStatus($0, item.id) }
                }
                if let detail = item.detail {
                    Text(detail).font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).lineLimit(expanded ? nil : 3)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                meta
                if expanded {
                    ForEach(Array(item.notes.enumerated()), id: \.offset) { _, n in
                        Text("\(AgentLiveLine.label(client: n.by)): \(n.text)").font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if noting {
                    HStack(spacing: 6) {
                        TextField("Add a note", text: $note).textFieldStyle(.roundedBorder).font(.system(size: 12.5))
                            .onSubmit { save() }
                        Button("Add") { save() }.buttonStyle(QuietButton()).disabled(note.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(fresh ? Palette.coral : Palette.hairline, lineWidth: fresh ? 2 : 1))
        .contextMenu {
            Button("Rename") { title = item.title; editing = true; focused = true }
            Button("Add a note") { noting = true }
            Divider()
            ForEach(SessionWork.Status.allCases, id: \.self) { s in Button(WorkBoard.label(s)) { work.setStatus(s, item.id) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.id), \(item.title), \(WorkBoard.label(item.status))")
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
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .padding(.horizontal, 8).frame(height: 22)
        .background(Capsule().fill(Palette.raised))
        .accessibilityLabel("Status: \(WorkBoard.label(status))")
    }
}

/// The work log as a timeline: who, when, what.
private struct WorkLog: View {
    let log: [SessionWork.LogEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Work log")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(log.reversed().enumerated()), id: \.offset) { _, e in
                    HStack(alignment: .top, spacing: 10) {
                        Circle().fill(e.kind == .fix ? Palette.others : Palette.coral).frame(width: 7, height: 7).padding(.top, 5)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.text).font(.system(size: 12.5)).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                            Text("\(AgentLiveLine.label(client: e.by)) · \(e.at.date.formatted(date: .omitted, time: .shortened))"
                                 + (e.items.isEmpty ? "" : " · " + e.items.joined(separator: ", ")))
                                .font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
                        }
                    }
                    .padding(.vertical, 5)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
