import AnnotateCore
import SwiftUI

/// Everything of the app at the left: record, search, the library, people, topics,
/// the views and the settings. ⌃⌘S folds it to a rail of icons.
struct Sidebar: View {
    @Bindable var state: SessionsState
    @State private var allPeople = false
    @State private var allTopics = false
    /// True while the list is scrolled down. A line then parts it from the search and the filter
    /// above it, so a row that goes under them does not read as a row of theirs.
    @State private var scrolled = false

    private var library: LibraryModel { state.library }

    var body: some View {
        VStack(spacing: 0) {
            HeaderRow(line: false) {
                Spacer()
                SidebarToggle(state: state)
            }
            VStack(spacing: 10) {
                SidebarTitleRow { RecordButton().guideTarget(.record, state) }
                SearchButton { state.openSearch() }.guideTarget(.search, state)
                HStack {
                    MomentsFilter(state: state)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 10)
            Rectangle().fill(Palette.hairline).frame(height: 1).opacity(scrolled ? 1 : 0)
                .accessibilityHidden(true)
                .place(scrolled ? "sidebar line: on" : "sidebar line: off")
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

    /// The air above the first row of the list. With it a row that is scrolled to the top
    /// edge keeps a distance from the filter above the list.
    static let listTop: CGFloat = 6

    private var places: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(LibraryOrganizer.Scope.sidebar, id: \.self) { scope in
                    if ![.pinned, .openItems].contains(scope) || library.count(scope) > 0 { row(scope, library.count(scope)) }
                }
                group("People", library.people, all: $allPeople) { .person($0) }
                topics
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
            .padding(.horizontal, 8).padding(.top, Self.listTop).padding(.bottom, 12)
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 0.5 } action: { _, now in scrolled = now }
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

    /// The topics that the person pinned. "Show all" lists every topic, and a right click pins one.
    @ViewBuilder private var topics: some View {
        let items = library.topics
        if !items.isEmpty {
            let pinned = items.filter { library.isPinned(topic: $0.name) }
            SidebarHeading("Topics")
            ForEach(allTopics ? items : pinned, id: \.name) { topic($0.name, $0.count) }
            if allTopics, pinned.isEmpty {
                Text("Right-click a topic to pin it here.").font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
                    .padding(.leading, 36).padding(.vertical, 4)
            }
            if !(pinned.count == items.count) {
                Button(allTopics ? (pinned.isEmpty ? "Show less" : "Show pinned only") : "Show all \(items.count)") { allTopics.toggle() }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.textSecondary)
                    .padding(.leading, 34).frame(height: 26)
            }
        }
    }

    private func topic(_ name: String, _ count: Int) -> some View {
        let on = library.isPinned(topic: name)
        return row(.topic(name), count)
            .contextMenu { Button(on ? "Unpin Topic" : "Pin Topic") { library.togglePin(topic: name) } }
            .accessibilityAction(named: on ? "Unpin topic" : "Pin topic") { library.togglePin(topic: name) }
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

/// The mark and the name, as at the head of the sidebar. The guide cards wear the same.
struct BrandHead: View {
    var size: CGFloat = 24

    var body: some View {
        HStack(spacing: 8) {
            AnnotateMark(lineWidth: size * 0.133).frame(width: size, height: size)
            Text("Annotate").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Annotate")
        .accessibilityAddTraits(.isHeader)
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

/// The mark and the name of the app, and the record button at the right.
///
/// The name stays whole in one line. While a recording runs the button is wider ("Stop 00:18"),
/// and the row of the sidebar has no room for both: then the button gets shorter, not the name.
struct SidebarTitleRow<Trailing: View>: View {
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            // The mark and the name, as on the guide cards. The name never breaks in two.
            BrandHead().fixedSize()
            // The button takes the room that is left, and picks the label that fits in it.
            trailing.frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// "Record", or "Stop 12:04" while a recording runs. In a short row it shows the time alone,
/// with the stop square.
struct RecordButton: View {
    private var status: RecordingStatus { .shared }

    var body: some View {
        Button { status.toggle?() } label: {
            if let since = status.since {
                TimelineView(.periodic(from: since, by: 1)) { _ in
                    let time = RecordingClock.text(since: since)
                    ViewThatFits(in: .horizontal) {
                        running("Stop " + time)
                        running(time)
                    }
                }
            } else {
                HStack(spacing: 6) { Circle().frame(width: 8, height: 8); Text("Record") }.fixedSize()
            }
        }
        .buttonStyle(CoralButton()).fixedSize(horizontal: false, vertical: true)
        .help(status.since == nil ? "Record the screen and the sound (⇧⌘R)" : "Stop the recording (⇧⌘R)")
        .accessibilityLabel(status.since == nil ? "Record" : "Stop recording")
    }

    private func running(_ text: String) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).frame(width: 8, height: 8)
            Text(text).monospacedDigit()
        }
        .fixedSize()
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

/// "With moments" under the search: a filter of the library, on or off.
struct MomentsFilter: View {
    @Bindable var state: SessionsState
    @State private var hover = false

    private var on: Bool { state.page == .library && state.library.organizer.scope == .moments && state.library.query.isEmpty }

    var body: some View {
        let n = state.library.count(.moments)
        Button { state.show(scope: on ? .all : .moments) } label: {
            HStack(spacing: 6) {
                Image(systemName: on ? "checkmark" : LibraryOrganizer.Scope.moments.symbol).font(.system(size: 11, weight: .semibold))
                Text("With moments").font(.system(size: 12, weight: .medium))
                Text("\(n)").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Palette.textTertiary)
            }
            .foregroundStyle(on ? Palette.coralText : Palette.textSecondary)
            .padding(.horizontal, 10).frame(height: 26)
            .background(Capsule().fill(ground))
            .overlay(Capsule().strokeBorder(on ? Palette.coral.opacity(0.5) : Palette.hairline))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(on ? "Show every session" : "Show only the sessions with moments")
        .accessibilityLabel("With moments, \(n)")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private var ground: Color { on ? Palette.selection : hover ? Palette.hover : Color.clear }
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
