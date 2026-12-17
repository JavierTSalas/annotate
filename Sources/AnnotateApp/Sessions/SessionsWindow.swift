import AnnotateCore
import AppKit
import SwiftUI

/// The Sessions window: a sidebar to organize, the list of sessions, and the
/// review of the selected one, with its transcript at the side.
///
/// The menu bar item and the Dock icon open it through `AppHooks.openSessions`.
/// The window is made once and kept, so a second open is instant.
@MainActor
final class SessionsWindow: NSWindowController, NSWindowDelegate {
    private(set) static var shared: SessionsWindow?

    let library: LibraryModel
    let state: SessionsState
    private var keyMonitor: Any?

    /// Opens the window on `root`, or brings it to the front.
    static func show(root: URL) {
        if let shared, shared.library.library.root.standardizedFileURL == root.standardizedFileURL {
            shared.present()
            return
        }
        shared?.close()
        let window = SessionsWindow(root: root)
        shared = window
        window.present()
    }

    /// Builds the window off screen after launch, so that the first open is
    /// as fast as the next ones. Nothing shows.
    static func prewarm(root: URL) {
        guard shared == nil else { return }
        let window = SessionsWindow(root: root)
        shared = window
        window.window?.contentView?.layoutSubtreeIfNeeded()
        Task { await window.library.refresh() }
    }

    init(root: URL, syncQueueURL: URL? = SessionLibrary.defaultSyncQueueURL) {
        library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: syncQueueURL))
        state = SessionsState(library: library)
        let window = Self.makeWindow()
        window.contentView = NSHostingView(rootView: SessionsRootView(state: state))
        window.center()
        window.setFrameAutosaveName("AnnotateSessions")
        super.init(window: window)
        window.delegate = self
    }

    /// The window without its content. The tests draw into the same one, so
    /// that the title bar and its safe area count there too.
    static func makeWindow(size: CGSize = CGSize(width: 1320, height: 820)) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Sessions"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // An empty unified toolbar gives the tall title bar, so the window
        // buttons sit in the middle of the 52 pt header rows.
        let toolbar = NSToolbar(identifier: "AnnotateSessions")
        window.titlebarSeparatorStyle = .none
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 760, height: 520)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        return window
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        library.startWatching()
        installKeys()
        Task { await library.refresh() }
    }

    func windowWillClose(_ notification: Notification) {
        library.stopWatching()
        state.review?.pause()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: Keys

    /// Space, J K L and the arrows drive playback while no text field has
    /// focus. Up and down pick the session. Command-F finds in the library,
    /// Command-Shift-F in the transcript.
    private func installKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.window === self.window else { return false }
                return self.handle(event)
            }
            return handled ? nil : event
        }
    }

    func handle(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods == .command, chars == "f" { state.mode = .sessions; state.focus = .library; return true }
        if mods == [.command, .shift], chars == "f" {
            state.showTranscript = true
            state.focus = .transcript
            return true
        }
        if event.keyCode == 53 { // Esc leaves a search field.
            if state.focus != nil { state.focus = nil; return true }
            return false
        }
        // In the library search field, up and down still move through the list.
        let inLibrarySearch = state.focus == .library
        if inLibrarySearch, mods.subtracting([.numericPad, .function]).isEmpty {
            if event.keyCode == 126 { library.move(by: -1); return true }
            if event.keyCode == 125 { library.move(by: 1); return true }
        }
        if window?.firstResponder is NSTextView { return false }
        guard mods.subtracting([.numericPad, .function]).isEmpty, state.mode == .sessions else { return false }
        switch event.keyCode {
        case 126: library.move(by: -1); return true           // up
        case 125: library.move(by: 1); return true            // down
        default: break
        }
        guard let review = state.review else { return false }
        switch event.keyCode {
        case 49: review.togglePlay(); return true             // space
        case 123: review.skip(byMs: -5_000); return true      // left
        case 124: review.skip(byMs: 5_000); return true       // right
        default: break
        }
        if let c = chars.first, "jkl".contains(c) { review.shuttle(c); return true }
        return false
    }
}

/// What the root view shows: the library, the open review, and the focus.
@MainActor
@Observable
final class SessionsState {
    enum Focus: Hashable { case library, transcript }
    enum Mode: String, Hashable, CaseIterable { case sessions = "Sessions", calendar = "Calendar", storage = "Storage" }

    let library: LibraryModel
    let insights: InsightsWorker
    let calendar: CalendarModel
    let storage: StorageModel
    var mode: Mode = .sessions
    var showSidebar = true
    var showTranscript = true
    private(set) var review: ReviewModel?
    private(set) var loadingId: String?
    var focus: Focus?

    init(library: LibraryModel, settings: SettingsStore = .shared, calendarAccess: (any CalendarAccess)? = GoogleCalendarAccess(),
         storageBackend: (any StorageBackend)? = nil) {
        self.library = library
        insights = InsightsWorker(library: library, settings: settings)
        calendar = CalendarModel(library: library, access: calendarAccess)
        storage = StorageModel(backend: storageBackend ?? DriveStorageBackend(settings: settings.settings, root: library.library.root),
                               settings: settings, root: library.library.root)
        storage.onChange = { [weak self] in self?.filesMoved() }
        library.onRefresh = { [weak self] in self?.refreshed() }
    }

    /// New insights or sync state reach the open review, and insights start.
    private func refreshed() {
        insights.kick()
        calendar.rejoin()
        if let review, let fresh = library.library.entries.first(where: { $0.id == review.entry.id }), fresh != review.entry {
            review.entry = fresh
        }
    }

    /// Files moved to or from Drive: read the folder and the open session again.
    private func filesMoved() {
        Task {
            await library.refresh()
            if let entry = review?.entry {
                review?.close()
                review = nil
                await open(entry)
            }
        }
    }

    /// Shows a session from the calendar or the Storage page.
    func openFromCalendar(_ id: String) {
        library.query = ""
        library.organizer.scope = .all
        library.selection = id
        mode = .sessions
    }

    /// Picks a sidebar scope and shows the list.
    func show(scope: LibraryOrganizer.Scope) {
        library.organizer.scope = scope
        mode = .sessions
    }

    /// Opens the selected session. The file reads run off the main thread.
    func open(_ entry: LibraryEntry?) async {
        guard let entry else { review?.close(); review = nil; return }
        if review?.entry.id == entry.id {
            if let ms = library.takePendingSeek(for: entry.id) { review?.seek(toMs: ms) }
            return
        }
        loadingId = entry.id
        let folder = entry.folder
        let loaded = await Task.detached(priority: .userInitiated) { try? SessionReview(folder: folder) }.value
        guard loadingId == entry.id else { return }
        loadingId = nil
        review?.close()
        review = loaded.map { ReviewModel(review: $0, entry: entry) }
        if let ms = library.takePendingSeek(for: entry.id) { review?.seek(toMs: ms) }
    }
}

/// Sizes shared by the columns, so that their header rows line up.
enum SessionsMetrics {
    /// The header row of each column: the height of a unified title bar.
    static let header: CGFloat = 52
    /// Room for the close, minimize and zoom buttons.
    static let windowButtons: CGFloat = 78
    static let sidebarWidth: CGFloat = 212
    static let listWidth: CGFloat = 296
    static let transcriptWidth: CGFloat = 340
}

struct SessionsRootView: View {
    @Bindable var state: SessionsState
    @FocusState private var libraryFocused: Bool
    @FocusState private var transcriptFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            if state.showSidebar {
                SessionsSidebar(state: state)
                    .frame(width: SessionsMetrics.sidebarWidth)
                    .transition(.move(edge: .leading))
                VDivider()
            }
            content
        }
        .background(Palette.ground, ignoresSafeAreaEdges: [])
        .ignoresSafeArea()
        .tint(Palette.coral)
        .animation(BrandTokens.easeOut, value: state.showSidebar)
        .animation(BrandTokens.easeOut, value: state.showTranscript)
        .task(id: "\(state.library.selection ?? "")#\(state.library.seekToken)") { await state.open(state.library.selectedEntry) }
        .onChange(of: state.focus) { _, f in
            libraryFocused = f == .library
            transcriptFocused = f == .transcript
        }
        .onChange(of: libraryFocused) { _, on in if on { state.focus = .library } else if state.focus == .library { state.focus = nil } }
        .onChange(of: transcriptFocused) { _, on in if on { state.focus = .transcript } else if state.focus == .transcript { state.focus = nil } }
    }

    @ViewBuilder private var content: some View {
        switch state.mode {
        case .calendar:
            CalendarWeekView(model: state.calendar, leading: AnyView(leadingInset)) { state.openFromCalendar($0) }
        case .storage:
            StorageView(model: state.storage, leading: AnyView(leadingInset)) { state.openFromCalendar($0) }
        case .sessions:
            SessionList(state: state, searchFocused: $libraryFocused)
                .frame(width: SessionsMetrics.listWidth)
            VDivider()
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// With the sidebar hidden, the first column leaves room for the window buttons.
    private var leadingInset: some View {
        HStack(spacing: 4) {
            if !state.showSidebar {
                Color.clear.frame(width: SessionsMetrics.windowButtons - 12, height: 1)
                SidebarToggle(state: state)
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let review = state.review {
            ReviewView(model: review, state: state, transcriptSearchFocused: $transcriptFocused)
                .id(review.entry.id)
                .transition(.opacity)
        } else {
            VStack(spacing: 0) {
                HeaderRow { Spacer() }
                Group {
                    if state.loadingId != nil {
                        ProgressView().controlSize(.small)
                    } else {
                        EmptyMessage(symbol: "rectangle.stack",
                                     title: state.library.loaded ? (state.library.visible.isEmpty ? "Nothing here yet" : "Pick a session")
                                                                 : "Loading sessions…",
                                     detail: state.library.loaded && state.library.allEntries.isEmpty
                                        ? "Start a recording from the menu bar. Each meeting shows up here." : nil)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: Sidebar

/// Library scopes, people and topics, then Calendar and Storage.
struct SessionsSidebar: View {
    @Bindable var state: SessionsState

    private var library: LibraryModel { state.library }

    var body: some View {
        VStack(spacing: 0) {
            HeaderRow {
                Spacer()
                SidebarToggle(state: state)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(LibraryOrganizer.Scope.smart, id: \.self) { scope in
                        if scope != .pinned || library.count(.pinned) > 0 {
                            row(scope, count: library.count(scope))
                        }
                    }
                    let people = library.people
                    if !people.isEmpty {
                        SidebarHeading("People")
                        ForEach(people, id: \.name) { p in row(.person(p.name), count: p.count) }
                    }
                    let topics = library.topics
                    if !topics.isEmpty {
                        SidebarHeading("Topics")
                        ForEach(topics, id: \.name) { t in row(.topic(t.name), count: t.count) }
                    }
                    SidebarHeading("Views")
                    SidebarItem(title: "Calendar", symbol: "calendar.day.timeline.left", count: nil,
                                selected: state.mode == .calendar) { state.mode = .calendar }
                    SidebarItem(title: "Storage", symbol: "externaldrive", count: nil,
                                selected: state.mode == .storage) { state.mode = .storage }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            InsightsFooter(worker: state.insights)
        }
        .background(Palette.sidebar, ignoresSafeAreaEdges: [])
    }

    private func row(_ scope: LibraryOrganizer.Scope, count: Int) -> some View {
        SidebarItem(title: scope.title, symbol: scope.symbol, count: count,
                    selected: state.mode == .sessions && library.organizer.scope == scope) {
            state.show(scope: scope)
        }
    }
}

struct SidebarHeading: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Palette.textTertiary)
            .padding(.horizontal, 8)
            .padding(.top, 14)
            .padding(.bottom, 3)
    }
}

struct SidebarItem: View {
    let title: String
    let symbol: String
    let count: Int?
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(selected ? Palette.coralText : Palette.textSecondary)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let count {
                    Text("\(count)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Palette.textTertiary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? Palette.selection : hover ? Palette.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SidebarToggle: View {
    @Bindable var state: SessionsState

    var body: some View {
        IconButton(symbol: "sidebar.left", help: state.showSidebar ? "Hide the sidebar (⌃⌘S)" : "Show the sidebar (⌃⌘S)") {
            state.showSidebar.toggle()
        }
    }
}

// MARK: Shared pieces

/// A column header: 52 pt high, a hairline below, and it drags the window.
struct HeaderRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 6) { content }
            .padding(.horizontal, 12)
            .frame(height: SessionsMetrics.header)
            .frame(maxWidth: .infinity)
            .background(WindowDragArea())
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.hairline).frame(height: 1) }
    }
}

struct VDivider: View {
    var body: some View { Rectangle().fill(Palette.hairline).frame(width: 1) }
}

/// A borderless icon button of the header rows.
struct IconButton: View {
    let symbol: String
    let help: String
    var active = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? Palette.coralText : Palette.textSecondary)
                .frame(width: 28, height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hover ? Palette.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

struct EmptyMessage: View {
    let symbol: String
    let title: String
    var detail: String?

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 26, weight: .light)).foregroundStyle(Palette.textTertiary)
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
            if let detail {
                Text(detail).font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 260)
            }
        }
        .padding(20)
    }
}

/// An empty area that moves the window, as a title bar does.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}
