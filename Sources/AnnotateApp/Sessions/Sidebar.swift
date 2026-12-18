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
            ScrollViewReader { list in
                places
                    .onAppear { list.scrollTo(selected) }
                    // A page that opens from the search, the menu or a key is in view here too.
                    .onChange(of: selected) { _, now in list.scrollTo(now) }
            }
            if let update = DevUpdates.shared.offer {
                UpdateRow(update: update, problem: DevUpdates.shared.problem) { DevUpdates.shared.install() }
                    .padding(.horizontal, 10).padding(.bottom, 10)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            NamesFooter(state: state)
        }
        .background(Palette.sidebar, ignoresSafeAreaEdges: [])
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
    }

    /// The row that is marked: the scope of the library, or the page.
    private var selected: AnyHashable {
        state.page == .library ? AnyHashable(library.organizer.scope) : AnyHashable(state.page)
    }

    private var places: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(LibraryOrganizer.Scope.smart, id: \.self) { scope in
                    if ![.pinned, .openItems].contains(scope) || library.count(scope) > 0 { row(scope, library.count(scope)) }
                }
                group("People", library.people, all: $allPeople) { .person($0) }
                group("Topics", library.topics, all: $allTopics) { .topic($0) }
                SidebarHeading("Views")
                page("Calendar", "calendar", .calendar)
                SidebarItem(title: "Dictionary", symbol: "character.book.closed", count: state.dictionary.newCount > 0 ? state.dictionary.newCount : nil,
                            selected: state.page == .dictionary) { state.show(.dictionary) }
                    .id(SessionsState.Page.dictionary)
                    .accessibilityValue(state.dictionary.newCount > 0 ? "\(state.dictionary.newCount) new words" : "")
                page("Storage", "externaldrive", .storage)
                SidebarHeading("Settings")
                ForEach(SettingsWindow.Pane.allCases, id: \.self) { p in
                    SidebarItem(title: p.title, symbol: p.symbol, selected: state.page == .settings(p),
                                dot: needsAttention(p)) { state.show(.settings(p)) }
                        .id(SessionsState.Page.settings(p))
                }
            }
            .padding(.horizontal, 8).padding(.bottom, 12)
        }
        .scrollIndicators(.never)
        // A row that is scrolled into view keeps some air above the footer.
        .safeAreaPadding(.bottom, 6)
    }

    private func row(_ scope: LibraryOrganizer.Scope, _ count: Int) -> some View {
        SidebarItem(title: scope.title, symbol: scope.symbol, count: count,
                    selected: state.page == .library && library.organizer.scope == scope && library.query.isEmpty) { state.show(scope: scope) }
            .id(scope)
    }

    private func needsAttention(_ p: SettingsWindow.Pane) -> Bool {
        switch p {
        case .permissions: return PermissionCenter.shared.needsAttention
        case .agents: return state.demo.invites
        default: return false
        }
    }

    private func page(_ title: String, _ symbol: String, _ page: SessionsState.Page) -> some View {
        SidebarItem(title: title, symbol: symbol, selected: state.page == page) { state.show(page) }.id(page)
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
            icon("character.book.closed", "Dictionary", state.page == .dictionary) { state.show(.dictionary) }
            icon("externaldrive", "Storage", state.page == .storage) { state.show(.storage) }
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
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ground))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(title)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var ground: Color { selected ? Palette.selection : hover ? Palette.hover : Color.clear }

    /// The title, the count, and that it needs the person.
    private var spoken: String {
        var text = title
        if let count { text += ", \(count)" }
        if dot { text += ", needs attention" }
        return text
    }
}

struct SidebarToggle: View {
    @Bindable var state: SessionsState

    var body: some View {
        IconButton(symbol: "sidebar.left", help: state.showSidebar ? "Fold the sidebar (⌃⌘S)" : "Show the sidebar (⌃⌘S)") { state.showSidebar.toggle() }
    }
}
