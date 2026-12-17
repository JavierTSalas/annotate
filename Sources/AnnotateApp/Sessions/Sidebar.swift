import AnnotateCore
import SwiftUI

/// Everything of the app at the left: record, search, the library, people, topics,
/// the views and the settings. ⌃⌘S folds it to a rail of icons.
struct Sidebar: View {
    @Bindable var state: SessionsState
    @State private var allPeople = false
    @State private var allTopics = false

    private var library: LibraryModel { state.library }

    var body: some View {
        VStack(spacing: 0) {
            HeaderRow(line: false) {
                Spacer()
                SidebarToggle(state: state)
            }
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    AnnotateMark(lineWidth: 3.2).frame(width: 24, height: 24)
                    Text("Annotate").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    RecordButton().guideTarget(.record, state)
                }
                SearchButton { state.openSearch() }.guideTarget(.search, state)
            }
            .padding(.horizontal, 14).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(LibraryOrganizer.Scope.smart, id: \.self) { scope in
                        if scope != .pinned || library.count(.pinned) > 0 { row(scope, library.count(scope)) }
                    }
                    group("People", library.people, all: $allPeople) { .person($0) }
                    group("Topics", library.topics, all: $allTopics) { .topic($0) }
                    SidebarHeading("Views")
                    page("Calendar", "calendar", .calendar)
                    page("Storage", "externaldrive", .storage)
                    SidebarItem(title: "Dictionary", symbol: "character.book.closed",
                                count: state.dictionary.newCount > 0 ? state.dictionary.newCount : nil,
                                selected: state.page == .dictionary) { state.show(.dictionary) }
                        .accessibilityValue(state.dictionary.newCount > 0 ? "\(state.dictionary.newCount) new words" : "")
                    SidebarHeading("Settings")
                    ForEach(SettingsWindow.Pane.allCases, id: \.self) { p in
                        SidebarItem(title: p.title, symbol: p.symbol, selected: state.page == .settings(p),
                                    dot: p == .permissions && PermissionCenter.shared.needsAttention) { state.show(.settings(p)) }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 12)
            }
            .scrollIndicators(.never)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            NamesFooter(state: state)
        }
        .background(Palette.sidebar, ignoresSafeAreaEdges: [])
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
    }

    private func row(_ scope: LibraryOrganizer.Scope, _ count: Int) -> some View {
        SidebarItem(title: scope.title, symbol: scope.symbol, count: count,
                    selected: state.page == .library && library.organizer.scope == scope && library.query.isEmpty) { state.show(scope: scope) }
    }

    private func page(_ title: String, _ symbol: String, _ page: SessionsState.Page) -> some View {
        SidebarItem(title: title, symbol: symbol, selected: state.page == page) { state.show(page) }
    }

    @ViewBuilder private func group(_ title: String, _ items: [(name: String, count: Int)], all: Binding<Bool>,
                                    scope: @escaping (String) -> LibraryOrganizer.Scope) -> some View {
        if !items.isEmpty {
            SidebarHeading(title)
            ForEach(all.wrappedValue ? items : Array(items.prefix(6)), id: \.name) { row(scope($0.name), $0.count) }
            if items.count > 6 {
                Button(all.wrappedValue ? "Show less" : "Show all \(items.count)") { all.wrappedValue.toggle() }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.textSecondary)
                    .padding(.leading, 34).frame(height: 26)
            }
        }
    }
}

/// The sidebar as icons, 52 pt wide.
struct SidebarRail: View {
    @Bindable var state: SessionsState

    var body: some View {
        VStack(spacing: 4) {
            Color.clear.frame(height: SessionsMetrics.header).background(WindowDragArea())
            AnnotateMark(lineWidth: 3).frame(width: 24, height: 24).padding(.bottom, 6)
            RailRecordButton()
            icon("magnifyingglass", "Search everything (⌘K)", false) { state.openSearch() }
            icon("rectangle.stack", "Library", state.page == .library) { state.show(.library) }
            icon("calendar", "Calendar", state.page == .calendar) { state.show(.calendar) }
            icon("externaldrive", "Storage", state.page == .storage) { state.show(.storage) }
            icon("character.book.closed", "Dictionary", state.page == .dictionary) { state.show(.dictionary) }
            Spacer()
            icon("gearshape", "Settings (⌘,)", { if case .settings = state.page { return true }; return false }()) { state.show(.settings(.general)) }
            icon("sidebar.left", "Show the sidebar (⌃⌘S)", false) { state.showSidebar = true }.padding(.bottom, 10)
        }
        .frame(maxHeight: .infinity)
        .background(Palette.sidebar, ignoresSafeAreaEdges: [])
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
    }

    private func icon(_ symbol: String, _ help: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        IconButton(symbol: symbol, help: help, active: on, action: action)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Palette.selection : .clear))
    }
}

/// "Record", or "Stop 12:04" while a recording runs.
struct RecordButton: View {
    private var status: RecordingStatus { .shared }

    var body: some View {
        Button { status.toggle?() } label: {
            if let since = status.since {
                TimelineView(.periodic(from: since, by: 1)) { _ in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).frame(width: 8, height: 8)
                        Text("Stop " + RecordingClock.text(since: since)).monospacedDigit()
                    }
                }
            } else {
                HStack(spacing: 6) { Circle().frame(width: 8, height: 8); Text("Record") }
            }
        }
        .buttonStyle(CoralButton()).fixedSize()
        .help(status.since == nil ? "Record the screen and the sound (⇧⌘R)" : "Stop the recording (⇧⌘R)")
        .accessibilityLabel(status.since == nil ? "Record" : "Stop recording")
    }
}

private struct RailRecordButton: View {
    private var status: RecordingStatus { .shared }

    var body: some View {
        Button { status.toggle?() } label: {
            Group { if status.since == nil { Circle() } else { RoundedRectangle(cornerRadius: 3) } }
                .foregroundStyle(BrandTokens.onCoral).frame(width: 11, height: 11)
                .frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.coral))
        }
        .buttonStyle(PressStyle())
        .help(status.since == nil ? "Record (⇧⌘R)" : "Stop (⇧⌘R)").accessibilityLabel(status.since == nil ? "Record" : "Stop recording")
    }
}

/// Looks like a field and opens the search panel.
struct SearchButton: View {
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                Text("Search everything")
                Spacer(minLength: 2)
                KeyHint("⌘K")
            }
            .font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
            .padding(.leading, 10).padding(.trailing, 6).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(hover ? Palette.textTertiary : Palette.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .accessibilityLabel("Search everything")
    }
}

struct SidebarHeading: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View { SectionTitle(text).padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 4) }
}

struct SidebarItem: View {
    let title: String
    let symbol: String
    var count: Int?
    let selected: Bool
    /// A coral dot: something here needs the person.
    var dot = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? Palette.coralText : Palette.textSecondary).frame(width: 18)
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular)).foregroundStyle(Palette.text).lineLimit(1)
                Spacer(minLength: 4)
                if dot { Circle().fill(Palette.coral).frame(width: 7, height: 7) }
                if let count { Text("\(count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(Palette.textTertiary) }
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Palette.selection : hover ? Palette.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(title)
        .accessibilityLabel(title + (count.map { ", \($0)" } ?? "") + (dot ? ", needs attention" : ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SidebarToggle: View {
    @Bindable var state: SessionsState

    var body: some View {
        IconButton(symbol: "sidebar.left", help: state.showSidebar ? "Fold the sidebar (⌃⌘S)" : "Show the sidebar (⌃⌘S)") { state.showSidebar.toggle() }
    }
}

/// What writes the names, and whether it is done.
struct NamesFooter: View {
    let state: SessionsState
    private var worker: InsightsWorker { state.insights }

    var body: some View {
        Button {
            if let m = worker.waitsForYes { state.consent = ConsentRequest(model: m) } else { state.show(.settings(.sync)) }
        } label: {
            HStack(spacing: 9) {
                Group {
                    if case .running = worker.status { ProgressView().controlSize(.mini) } else {
                        Image(systemName: "sparkles").foregroundStyle(worker.model == .off ? Palette.textTertiary : Palette.coralText)
                    }
                }
                .frame(width: 18)
                Text(worker.statusText).font(.system(size: 12)).foregroundStyle(trouble ? Palette.coralText : Palette.textSecondary)
                    .lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 17).frame(minHeight: 42).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(worker.statusText + (worker.waitsForYes == nil ? ". Click for the settings." : ". Click to see what it sends."))
    }

    private var trouble: Bool {
        switch worker.status {
        case .failed, .blocked: return true
        default: return false
        }
    }
}
