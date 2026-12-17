import AnnotateCore
import AppKit
import SwiftUI

/// The middle column: search, sort, and the sessions of the sidebar scope.
struct SessionList: View {
    @Bindable var state: SessionsState
    @FocusState.Binding var searchFocused: Bool

    private var model: LibraryModel { state.library }

    /// Rows by day when the list is in time order, else one group.
    private var groups: [(day: String, hits: [LibraryHit])] {
        let rows = model.visible
        let byDay = model.organizer.sort == .newest || model.organizer.sort == .oldest
        guard byDay else { return rows.isEmpty ? [] : [("", rows)] }
        var out: [(String, [LibraryHit])] = []
        for hit in rows {
            let day = SessionsStyle.day(hit.entry.startedAt)
            if out.last?.0 == day { out[out.count - 1].1.append(hit) } else { out.append((day, [hit])) }
        }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            HeaderRow {
                if !state.showSidebar {
                    Color.clear.frame(width: SessionsMetrics.windowButtons - 16, height: 1)
                    SidebarToggle(state: state)
                }
                SearchField(text: Binding(get: { model.query }, set: { model.query = $0 }),
                            prompt: "Search titles, people, words", focused: $searchFocused)
                SortMenu(model: model)
            }
            scopeBar
            if model.loaded && model.visible.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .background(Palette.list)
    }

    private var scopeBar: some View {
        HStack(spacing: 6) {
            Text(model.organizer.scope.title)
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
                .lineLimit(1)
            Text("\(model.visible.count)")
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(Palette.textTertiary)
            Spacer(minLength: 4)
            if model.organizer.scope != .all {
                Button { model.organizer.scope = .all } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Show all sessions")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 30)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1, pinnedViews: [.sectionHeaders]) {
                    ForEach(groups, id: \.day) { group in
                        Section {
                            ForEach(group.hits, id: \.entry.id) { hit in
                                LibraryRow(hit: hit, selected: hit.entry.id == model.selection,
                                           pinned: model.isPinned(hit.entry.id))
                                    .id(hit.entry.id)
                                    .onTapGesture { model.select(hit) }
                                    .contextMenu { RowMenu(entry: hit.entry, model: model) }
                            }
                        } header: {
                            if !group.day.isEmpty {
                                Text(group.day)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Palette.textTertiary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 3)
                                    .background(Palette.list)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
            .onChange(of: model.selection) { _, id in
                guard let id else { return }
                withAnimation(BrandTokens.easeOut) { proxy.scrollTo(id) }
            }
        }
    }

    private var emptyState: some View {
        let searching = !model.query.isEmpty
        return EmptyMessage(symbol: searching ? "magnifyingglass" : "film.stack",
                            title: searching ? "No match" : (model.allEntries.isEmpty ? "No sessions yet" : "Nothing in \(model.organizer.scope.title)"),
                            detail: searching ? "Search looks in titles, people, transcripts, topics and ink."
                                : (model.allEntries.isEmpty ? "Record a meeting from the menu bar." : nil))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The order of the list, and quick pin and Finder actions.
struct SortMenu: View {
    @Bindable var model: LibraryModel

    var body: some View {
        Menu {
            Picker("Sort", selection: $model.organizer.sort) {
                ForEach(LibraryOrganizer.Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.textSecondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 26, height: 26)
        .help("Sort: \(model.organizer.sort.rawValue)")
    }
}

/// The right-click menu of a row.
struct RowMenu: View {
    let entry: LibraryEntry
    let model: LibraryModel

    var body: some View {
        Button(model.isPinned(entry.id) ? "Unpin" : "Pin") { model.togglePin(entry.id) }
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.folder]) }
        if let link = entry.sync.link.flatMap(URL.init(string:)) {
            Button("Open in Google Drive") {
                if link.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([link]) } else { NSWorkspace.shared.open(link) }
            }
        }
        if entry.hasReviewPage {
            Button("Open Review Page") { NSWorkspace.shared.open(entry.folder.appendingPathComponent("review.html")) }
        }
        Divider()
        Button("Copy Title") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(entry.displayTitle, forType: .string)
        }
    }
}

/// One session: two lines, and a third for a search excerpt.
struct LibraryRow: View {
    let hit: LibraryHit
    let selected: Bool
    var pinned = false
    @State private var hover = false

    private var e: LibraryEntry { hit.entry }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if pinned {
                    Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Palette.coralText)
                }
                Text(e.displayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(SessionsStyle.time(e.startedAt))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Palette.textTertiary)
            }
            HStack(spacing: 8) {
                Text(SessionsStyle.length(e.durationMs))
                if e.moments > 0 {
                    Label("\(e.moments)", systemImage: "scribble").labelStyle(.titleAndIcon)
                        .help("\(e.moments) moments")
                }
                if e.hasTranscript { Image(systemName: "text.quote").help("Transcript") }
                if e.sync.state != .synced && e.sync.state != .local {
                    Image(systemName: SessionsStyle.syncSymbol(e.sync.state))
                        .foregroundStyle(e.sync.state == .failed ? Palette.coralText : Palette.textTertiary)
                        .help(SessionsStyle.syncLabel(e.sync))
                }
                Spacer(minLength: 0)
                if !e.people.isEmpty { PeopleStack(people: e.people, limit: 3, size: 16) }
            }
            .font(.system(size: 11))
            .foregroundStyle(Palette.textSecondary)
            .lineLimit(1)
            if let snippet = hit.snippet, hit.place != .title {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let ms = hit.offsetMs {
                        Text(SessionsStyle.clock(ms)).font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Palette.coralText)
                    }
                    Text(snippet).font(.system(size: 11)).foregroundStyle(Palette.textSecondary).lineLimit(2)
                }
            } else if let summary = e.insights?.summary {
                Text(summary).font(.system(size: 11)).foregroundStyle(Palette.textTertiary).lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(selected ? Palette.selection : hover ? Palette.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// A rounded search field with a clear button.
struct SearchField: View {
    @Binding var text: String
    let prompt: String
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.textTertiary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused(focused)
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.textTertiary)
                    .help("Clear")
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Palette.text)
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.field))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(focused.wrappedValue ? Palette.coral.opacity(0.8) : Palette.stroke,
                          lineWidth: focused.wrappedValue ? 1.5 : 1))
    }
}

/// Smart search: the model menu and what the worker does now.
struct InsightsFooter: View {
    let worker: InsightsWorker

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if case .running = worker.status {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "sparkles")
                        .foregroundStyle(worker.model == .off ? Palette.textTertiary : Palette.coralText)
                }
            }
            .frame(width: 14)
            Text(worker.statusText)
                .font(.system(size: 11))
                .foregroundStyle(isFailure ? Palette.coralText : Palette.textSecondary)
                .lineLimit(2)
                .help(worker.statusText)
            Spacer(minLength: 4)
            Menu {
                ForEach(InsightsModel.allCases, id: \.self) { m in
                    Button {
                        worker.setModel(m)
                    } label: {
                        if m == worker.model { Label(m.label, systemImage: "checkmark") } else { Text(m.label) }
                    }
                }
                Divider()
                Text("Claude Code on this Mac reads each transcript and writes insights.json: title, summary, topics, tags, chapters.")
            } label: {
                Image(systemName: "slider.horizontal.3").foregroundStyle(Palette.textSecondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Smart search model")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 38)
    }

    private var isFailure: Bool {
        switch worker.status {
        case .failed, .missingClaude: return true
        default: return false
        }
    }
}
