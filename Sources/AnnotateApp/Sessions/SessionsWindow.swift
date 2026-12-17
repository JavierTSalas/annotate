import AnnotateCore
import AppKit
import SwiftUI

/// The Sessions window: the library of every session on the left, the
/// review of the selected one on the right.
///
/// The menu bar item opens it through `AppHooks.openSessions`. The window is
/// made once and kept, so a second open is instant.
@MainActor
final class SessionsWindow: NSWindowController, NSWindowDelegate {
    private static var shared: SessionsWindow?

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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Sessions"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0x0A / 255, green: 0x0A / 255, blue: 0x0C / 255, alpha: 1)
        window.minSize = NSSize(width: 980, height: 640)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentView = NSHostingView(rootView: SessionsRootView(state: state))
        window.center()
        window.setFrameAutosaveName("AnnotateSessions")
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func present() {
        // A Dock icon and Command-Tab while the window is open, like a real app.
        NSApp.setActivationPolicy(.regular)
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
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: Keys

    /// Space, J K L and the arrows drive playback while no text field has
    /// focus. Command-F finds in the library, Command-Shift-F in the transcript.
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
        if mods == .command, chars == "f" { state.focus = .library; return true }
        if mods == [.command, .shift], chars == "f" { state.focus = .transcript; return true }
        if event.keyCode == 53 { // Esc leaves a search field.
            if state.focus != nil { state.focus = nil; return true }
            return false
        }
        if window?.firstResponder is NSTextView { return false }
        guard mods.subtracting([.numericPad, .function]).isEmpty, let review = state.review else { return false }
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
        library.selection = id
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

struct SessionsRootView: View {
    @Bindable var state: SessionsState
    @FocusState private var libraryFocused: Bool
    @FocusState private var transcriptFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Picker("View", selection: $state.mode) {
                    ForEach(SessionsState.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.top, 6)
                LibrarySidebar(model: state.library, insights: state.insights, searchFocused: $libraryFocused)
            }
                .frame(width: 300)
                .padding(.top, 28)
                .background(BrandTokens.surface)
            Rectangle().fill(BrandTokens.hairline).frame(width: 1)
            detail
                .padding(.top, 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(BrandTokens.ground)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .task(id: "\(state.library.selection ?? "")#\(state.library.seekToken)") { await state.open(state.library.selectedEntry) }
        .onChange(of: state.focus) { _, f in
            libraryFocused = f == .library
            transcriptFocused = f == .transcript
        }
        .onChange(of: libraryFocused) { _, on in if on { state.focus = .library } else if state.focus == .library { state.focus = nil } }
        .onChange(of: transcriptFocused) { _, on in if on { state.focus = .transcript } else if state.focus == .transcript { state.focus = nil } }
    }

    @ViewBuilder private var detail: some View {
        if state.mode == .calendar {
            CalendarWeekView(model: state.calendar) { state.openFromCalendar($0) }
        } else if state.mode == .storage {
            StorageView(model: state.storage) { state.openFromCalendar($0) }
        } else if let review = state.review {
            ReviewView(model: review, insights: state.insights, storage: state.storage, transcriptSearchFocused: $transcriptFocused)
                .id(review.entry.id)
                .transition(.opacity)
        } else if state.loadingId != nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "rectangle.stack").font(.system(size: 30)).foregroundStyle(BrandTokens.textTertiary)
                Text(state.library.loaded ? "Pick a session" : "Loading sessions…")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(BrandTokens.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
