import AnnotateCore
import AppKit
import SwiftUI

/// The one window of Annotate: the library, one open session, the calendar, the
/// storage page and the settings, with the sidebar at the left.
///
/// The menu bar item, the Dock icon and ⌘, open it.
/// The window is made once and kept, so a second open is instant.
@MainActor
final class SessionsWindow: NSWindowController, NSWindowDelegate {
    private(set) static var shared: SessionsWindow?

    let library: LibraryModel
    let state: SessionsState
    private var keyMonitor: Any?
    private var buttons: WindowButtons?
    /// The pages were built ahead, by `prewarm`.
    private var warmed = false

    /// Opens the window on `root`, or brings it to the front.
    static func show(root: URL) {
        if let shared, shared.library.library.root.standardizedFileURL == root.standardizedFileURL {
            shared.present()
            return
        }
        shared?.close()
        let window = SessionsWindow(root: root, indexURL: SessionLibrary.defaultIndexURL(root: root))
        shared = window
        window.present()
    }

    /// Builds the window off screen after launch, so that the first open is
    /// as fast as the next ones. Nothing shows.
    static func prewarm(root: URL) {
        if let shared {
            // Onboarding opened the window first. Its pages are built after it, in the same way.
            guard !shared.warmed, shared.library.library.root.standardizedFileURL == root.standardizedFileURL else { return }
            shared.warmed = true
            Task { await warmUp(shared.state) { shared.window?.contentView?.layoutSubtreeIfNeeded() } }
            return
        }
        let window = SessionsWindow(root: root, indexURL: SessionLibrary.defaultIndexURL(root: root))
        window.warmed = true
        shared = window
        window.window?.contentView?.layoutSubtreeIfNeeded()
        Task {
            await window.library.restore()
            await window.library.refresh()
            await warmUp(window.state) { window.window?.contentView?.layoutSubtreeIfNeeded() }
        }
    }

    /// True while the pen is on or a recording runs. Then nothing else takes the main thread.
    static var isBusy: () -> Bool = { RecordingStatus.shared.since != nil }

    /// Builds each page once, hidden, so that the first visit is as fast as the next ones.
    /// One page at a time, with a pause between them. `layout` draws the window that has the pages.
    static func warmUp(_ state: SessionsState, pause: Duration = .milliseconds(120), layout: () -> Void = {}) async {
        func wait() async {
            try? await Task.sleep(for: pause)
            // Nothing is built while the pen, a recording or onboarding needs the main thread.
            while isBusy() || state.onboarding != nil { try? await Task.sleep(for: .seconds(2)) }
        }
        for page in SessionsState.Page.all where !state.pages.pages.contains(page) {
            await wait()
            state.pages.keep(page)
            layout()
        }
        // The search panel and an open session are not pages. Their views are built once here,
        // with real rows, then dropped.
        let search = GlobalSearch(library: state.library)
        search.open()
        let panel = makeContent(SearchWarmUp(model: search).tint(Palette.coral).foregroundStyle(Palette.text))
        panel.frame = NSRect(x: 0, y: 0, width: 1080, height: 820)
        panel.layoutSubtreeIfNeeded()
        await wait()
        search.text = String(state.library.visible.first?.entry.displayTitle.prefix(1) ?? "a")
        await search.pending?.value
        panel.layoutSubtreeIfNeeded()
        guard let entry = state.library.visible.first(where: { $0.entry.hasRecording && $0.entry.hasTranscript })?.entry ?? state.library.visible.first?.entry
        else { return }
        let folder = entry.folder
        guard let review = await Task.detached(priority: .utility, operation: { try? SessionReview(folder: folder) }).value else { return }
        await wait()
        let model = ReviewModel(review: review, entry: entry)
        let host = makeContent(ReviewStageWarmUp(model: model, state: state).tint(Palette.coral).foregroundStyle(Palette.text))
        host.frame = NSRect(x: 0, y: 0, width: 1080, height: 820)
        host.layoutSubtreeIfNeeded()
        model.close()
    }

    init(root: URL, syncQueueURL: URL? = SessionLibrary.defaultSyncQueueURL, indexURL: URL? = nil, live: Bool = true) {
        library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: syncQueueURL, indexURL: indexURL))
        state = live
            ? SessionsState(library: library, agendaURL: SessionLibrary.defaultIndexURL(root: root).deletingPathExtension().appendingPathExtension("agenda.json"))
            : SessionsState(library: library, calendarAccess: nil, background: false)
        let window = Self.makeWindow()
        window.contentView = Self.makeContent(SessionsRootView(state: state))
        window.center()
        window.setFrameAutosaveName("AnnotateSessions")
        super.init(window: window)
        window.delegate = self
        buttons = WindowButtons(window)
    }

    /// The window without its content. The tests draw into the same one, so
    /// that the title bar and its safe area count there too.
    static func makeWindow(size: CGSize = CGSize(width: 1320, height: 820)) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Annotate"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.minSize = NSSize(width: 820, height: 560)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        // The window stays on the desktop where the person put it, as the windows of other apps
        // do. No moveToActiveSpace: with it, a switch to another desktop while Annotate was still
        // the active app took the window along, and it was gone from its own desktop. When the
        // person asks for the window (Dock, menu bar, banner), `present()` brings it to the
        // desktop in view.
        return window
    }

    /// The content view. The app and the tests use the same one.
    static func makeContent<V: View>(_ view: V) -> NSHostingView<V> {
        let host = NSHostingView(rootView: view)
        // Each page draws its own header row under the window buttons. Without this,
        // macOS stretches a scroll view up under the title bar.
        host.safeAreaRegions = []
        // The window has its own minimum size. Without this, each change measures the
        // smallest, the ideal and the largest size of the whole tree.
        host.sizingOptions = []
        return host
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func present() {
        hiddenForRecording = false
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            // On another desktop: out and in again, and it opens on the desktop in view.
            // A window in full screen has a desktop of its own and stays.
            if Self.leavesItsDesktop(visible: window.isVisible, onActiveSpace: window.isOnActiveSpace,
                                     fullScreen: window.styleMask.contains(.fullScreen)) {
                window.orderOut(nil)
            }
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        library.startWatching()
        installKeys()
        state.calendar.loadAgenda()
        Task {
            await library.restore()
            await library.refresh()
        }
        // Onboarding that the person left by a close of the window goes on at its step.
        if state.onboarding != nil { Onboarding.mainWindowDidShow() }
        // The guide shows once, to a person who has not seen it.
        // A guide that is open stays at its card when the window is asked for again.
        if !UserDefaults.standard.bool(forKey: Guide.seenKey), state.onboarding == nil, !state.inkTour, state.guide == nil {
            state.guide = Guide()
        }
    }

    /// The window was on screen when a recording started, and the recording hid it.
    private var hiddenForRecording = false

    /// A recording starts: the window goes off screen, so that it is not in the video.
    static func hideForRecording() { shared?.hideForRecording() }

    /// The recording stopped or did not start: the window comes back.
    static func restoreAfterRecording() { shared?.restoreAfterRecording() }

    /// A window in full screen or minimized stays as it is.
    func hideForRecording() {
        guard let window, window.isVisible, !window.isMiniaturized,
              !window.styleMask.contains(.fullScreen) else { return }
        hiddenForRecording = true
        window.orderOut(nil)
    }

    /// Only a window that the recording hid comes back, behind the app in use.
    /// Annotate does not take the focus.
    func restoreAfterRecording() {
        guard hiddenForRecording else { return }
        hiddenForRecording = false
        window?.orderFront(nil)
    }

    /// True when the window must leave the desktop where it is, to show where the person is.
    static func leavesItsDesktop(visible: Bool, onActiveSpace: Bool, fullScreen: Bool) -> Bool {
        visible && !onActiveSpace && !fullScreen
    }

    func windowDidBecomeKey(_ notification: Notification) { state.calendar.loadAgenda() }

    func windowWillClose(_ notification: Notification) {
        // Onboarding waits in the window at its step. Its watchers stop.
        if state.onboarding != nil { Onboarding.mainWindowWillClose() }
        state.endInkTour()
        library.stopWatching()
        state.review?.pause()
        // That page asks macOS twice a second. A closed window has no use for it.
        if state.page == .settings(.permissions) { state.show(.library) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: Keys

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

    private enum Key { static let up: UInt16 = 126, down: UInt16 = 125, left: UInt16 = 123, right: UInt16 = 124, esc: UInt16 = 53, enter: UInt16 = 36, space: UInt16 = 49 }

    /// The shortcuts of the window. The search panel and the guide take the keys first.
    func handle(_ event: NSEvent) -> Bool {
        if HotkeyRecorder.isCapturing { return false }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if state.sheet != nil { return false }
        // Onboarding has its own keys: its buttons and the hotkey step.
        if state.onboarding != nil { return false }
        if state.inkTour {
            guard [Key.esc, Key.enter, Key.space].contains(event.keyCode) else { return false }
            state.endInkTour()
            return true
        }
        if let guide = state.guide { return handle(guide, event.keyCode, mods) }
        if state.search.isOpen { return handleSearch(event.keyCode, mods, chars) }

        switch (mods, chars) {
        case (.command, "k"): state.openSearch(); return true
        case (.command, "f"):
            if state.isSessionOpen { findInTranscript() } else { state.openSearch() }
            return true
        case ([.command, .shift], "f") where state.isSessionOpen: findInTranscript(); return true
        case (.command, "[") where state.isSessionOpen: state.closeSession(); return true
        case ([.command, .shift], "c"): return copy { SessionActions.copyForAgent($0); state.say("Copied for your agent") }
        case ([.command, .option], "c"): return copy { SessionActions.copyPath($0); state.say("Copied the file path") }
        default: break
        }
        if state.isSessionOpen, mods == .command {
            if event.keyCode == Key.up { state.step(-1); return true }
            if event.keyCode == Key.down { state.step(1); return true }
        }
        if event.keyCode == Key.esc {
            if state.focus != nil { state.focus = nil; return true }
            if window?.firstResponder is NSTextView { return false }
            if state.isSessionOpen { state.closeSession(); return true }
            if !library.query.isEmpty { library.query = ""; return true }
            return false
        }
        if window?.firstResponder is NSTextView || !mods.isEmpty { return false }
        if let review = state.review { return handle(review, event.keyCode, chars) }
        guard state.page == .library else { return false }
        switch event.keyCode {
        case Key.up: library.move(by: -1); return true
        case Key.down: library.move(by: 1); return true
        case Key.enter:
            guard let id = library.selection else { return false }
            Task { await state.open(id: id) }
            return true
        default: return false
        }
    }

    /// The session that is open, or the one that the arrow keys are on.
    private func copy(_ run: (LibraryEntry) -> Void) -> Bool {
        guard let entry = state.review?.entry ?? (state.page == .library ? library.selectedEntry : nil) else { return false }
        run(entry)
        return true
    }

    private func findInTranscript() {
        state.showTranscript = true
        state.review?.tab = .transcript
        state.focus = .transcript
    }

    private func handle(_ review: ReviewModel, _ code: UInt16, _ chars: String) -> Bool {
        switch code {
        case Key.space: review.togglePlay(); return true
        case Key.left: review.skip(byMs: -5_000); return true
        case Key.right: review.skip(byMs: 5_000); return true
        default: break
        }
        switch chars {
        case "j", "k", "l": review.shuttle(chars.first!); return true
        case "c": review.showCaptions.toggle(); return true
        case "m": review.isMuted.toggle(); return true
        default: return false
        }
    }

    private func handleSearch(_ code: UInt16, _ mods: NSEvent.ModifierFlags, _ chars: String) -> Bool {
        switch code {
        case Key.up where mods.isEmpty: state.search.move(-1); return true
        case Key.down where mods.isEmpty: state.search.move(1); return true
        case Key.enter: state.search.choose(); return true
        case Key.esc: state.closeSearch(); return true
        default: break
        }
        if mods == .command, chars == "k" { state.closeSearch(); return true }
        if mods == .command, let n = Int(chars), (1...5).contains(n) { state.search.jump(to: n - 1); return true }
        return false
    }

    private func handle(_ guide: Guide, _ code: UInt16, _ mods: NSEvent.ModifierFlags) -> Bool {
        guard mods.isEmpty else { return false }
        switch code {
        case Key.esc: state.endGuide(); return true
        case Key.left: guide.back(); return true
        case Key.right, Key.enter, Key.space: if !guide.next() { state.endGuide() }; return true
        default: return true
        }
    }
}

/// The search panel with a focus of its own, for `warmUp`.
private struct SearchWarmUp: View {
    let model: GlobalSearch
    @FocusState private var focused: Bool

    var body: some View { SearchPanel(announces: false, model: model, focused: $focused) {} }
}

/// The review with a focus of its own, for `warmUp`.
private struct ReviewStageWarmUp: View {
    let model: ReviewModel
    let state: SessionsState
    @FocusState private var focused: Bool

    var body: some View { ReviewView(model: model, state: state, transcriptSearchFocused: $focused) }
}

/// Sizes shared by the columns, so that their header rows line up.
enum SessionsMetrics {
    /// The header row of each column: the height of a unified title bar.
    static let header: CGFloat = 52
    /// Room for the close, minimize and zoom buttons.
    static let windowButtons: CGFloat = 84
    static let sidebarWidth: CGFloat = 240
    static let railWidth: CGFloat = 52
    static let panelWidth: CGFloat = 392
    /// The column of the library, the dictionary and the storage: the same left edge on each page.
    static let column: CGFloat = 980
    static let inset: CGFloat = 32
    /// A page that is not as wide as this puts some rows below each other.
    static let narrowPage: CGFloat = 760
}

struct SessionsRootView: View {
    @Bindable var state: SessionsState
    @FocusState private var searchFocused: Bool
    @FocusState private var transcriptFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // The library stays under an open session, so that Back is instant and keeps the place.
            HStack(spacing: 0) {
                if state.showSidebar {
                    // The ink tour after onboarding brings it in from the left.
                    Sidebar(state: state).frame(width: SessionsMetrics.sidebarWidth)
                        .offset(x: state.tourSidebarIn ? 0 : -SessionsMetrics.sidebarWidth)
                        .opacity(state.tourSidebarIn ? 1 : 0)
                } else {
                    SidebarRail(state: state).frame(width: SessionsMetrics.railWidth)
                }
                VDivider()
                KeptPages(state: state).fills()
            }
            .opacity(state.isSessionOpen ? 0 : 1)
            .allowsHitTesting(!state.isSessionOpen && state.onboarding == nil && !state.inkTour)
            .accessibilityHidden(state.isSessionOpen || state.search.isOpen || state.guide != nil || state.onboarding != nil || state.inkTour)
            if let review = state.review {
                // No fade: the session is there in the first frame, as each page of the window is.
                ReviewView(model: review, state: state, transcriptSearchFocused: $transcriptFocused)
                    .accessibilityHidden(state.search.isOpen || state.guide != nil || state.onboarding != nil)
            }
            if state.inkTour { InkTourView(state: state).transition(.opacity) }
            if let onboarding = state.onboarding {
                // Onboarding takes the whole window. The sidebar and the pages stay built under it.
                OnboardingView(model: onboarding)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 1.03)))
                    .zIndex(2)
            }
            if state.search.isOpen {
                SearchPanel(model: state.search, focused: $searchFocused) { state.closeSearch() }
                    .transition(.opacity)
                    .onAppear { searchFocused = true }
            }
        }
        .overlay(alignment: .bottom) { ToastView(state: state) }
        .overlay(alignment: .topTrailing) { NoticeToasts(state: state) }
        .overlay { if let guide = state.guide { GuideView(guide: guide, state: state) } }
        .background(Palette.ground, ignoresSafeAreaEdges: [])
        .tint(Palette.coral)
        .foregroundStyle(Palette.text)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: state.search.isOpen)
        .sheet(item: $state.sheet) { sheet in
            switch sheet {
            case .agents: AgentsSheet(state: state) { state.sheet = nil }
            case .crashHelp(let folder): CrashHelpSheet(state: state, folder: folder) { state.sheet = nil }
            }
        }
        .sheet(item: $state.consent) { ConsentSheet(request: $0, state: state) }
        .confirmationDialog("Remove the demo?", isPresented: $state.confirmRemoveDemo) {
            Button("Move to Trash", role: .destructive) { state.removeDemo() }
        } message: {
            Text("The demo meeting goes to the Trash, with the words it added to the dictionary. You can add it again at any time.")
        }
        .onChange(of: state.focus) { _, f in
            searchFocused = f == .search
            transcriptFocused = f == .transcript
        }
        .onChange(of: transcriptFocused) { _, on in if on { state.focus = .transcript } else if state.focus == .transcript { state.focus = nil } }
    }

}

/// A short message at the bottom, with Undo when the step can go back.
struct ToastView: View {
    let state: SessionsState

    var body: some View {
        ZStack {
            if let toast = state.toast {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.others)
                    Text(toast.text).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text)
                    if !toast.undo.isEmpty { Button("Undo") { state.putBack(toast.undo, removing: toast.combined) }.buttonStyle(QuietButton()) }
                }
                .padding(.leading, 14).padding(.trailing, toast.undo.isEmpty ? 16 : 8).frame(height: 44)
                .floating(radius: 12, line: Palette.stroke, shadow: 0.2, blur: 16)
                .padding(.bottom, 24)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: state.toast)
    }
}
