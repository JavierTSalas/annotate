import AnnotateCore
import AppKit
import AVKit
import SwiftUI
import XCTest
@testable import AnnotateApp
import AnnotateDrive

/// Workstream L, sessions app: the Sessions window, offscreen.
///
/// Set `ANNOTATE_SNAPSHOT_DIR` to keep the PNGs.
@MainActor
final class SessionsWindowTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var settings: SettingsStore!

    override func setUp() async throws {
        root = tempFolder()
        // Keep the real settings file untouched. Smart search stays off.
        setenv("ANNOTATE_SETTINGS_FILE", root.appendingPathComponent("settings.json").path, 1)
        settings = SettingsStore(url: root.appendingPathComponent("settings.json"))
        PosterStore.shared = PosterStore(folder: tempFolder())
        try await SessionsDemo.write(into: root)
        defaults = UserDefaults(suiteName: "annotate.tests.\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        Self.keptWindows = []
        try? FileManager.default.removeItem(at: root)
    }

    /// A state with no calendar, a fake Drive and nothing in the background.
    private func makeState(_ root: URL? = nil, calendar: (any CalendarAccess)? = nil, storage: FakeStorage = FakeStorage(),
                           dictionary: DictionaryStore? = nil) -> SessionsState {
        let library = LibraryModel(library: SessionLibrary(root: root ?? self.root, syncQueueURL: nil), defaults: defaults)
        return SessionsState(library: library, settings: settings, calendarAccess: calendar, storageBackend: storage, background: false,
                             dictionaryStore: dictionary)
    }

    /// The library with its pictures loaded.
    private func libraryState(_ root: URL? = nil) async -> SessionsState {
        let state = makeState(root)
        await state.library.refresh()
        for hit in state.library.visible.prefix(12) { _ = await PosterStore.shared.image(hit.entry) }
        return state
    }

    /// The newest session, open.
    private func openState() async -> SessionsState {
        let state = await libraryState()
        await state.open(state.library.visible.first?.entry)
        return state
    }

    /// The person's report of build 430: "whenever I have the app open and I go to another desktop
    /// and then I go back, it's gone". With moveToActiveSpace, the window went along to the other
    /// desktop each time Annotate was still the active app there. It now stays where the person
    /// left it, and comes to the desktop in view only when the person asks for it (`present()`).
    func testTheWindowStaysOnItsDesktopAndComesWhenAskedFor() {
        let behavior = SessionsWindow.makeWindow().collectionBehavior
        XCTAssertFalse(behavior.contains(.moveToActiveSpace), "a switch of desktop does not take the window along")
        XCTAssertTrue(behavior.contains(.fullScreenPrimary), "full screen still works")
        XCTAssertFalse(behavior.contains(.canJoinAllSpaces), "it is on one desktop, not on all")
        // In view already: nothing moves. On another desktop: it leaves it. Full screen is a desktop of its own.
        XCTAssertFalse(SessionsWindow.leavesItsDesktop(visible: true, onActiveSpace: true, fullScreen: false))
        XCTAssertTrue(SessionsWindow.leavesItsDesktop(visible: true, onActiveSpace: false, fullScreen: false))
        XCTAssertFalse(SessionsWindow.leavesItsDesktop(visible: true, onActiveSpace: false, fullScreen: true))
        XCTAssertFalse(SessionsWindow.leavesItsDesktop(visible: false, onActiveSpace: false, fullScreen: false), "a closed window just opens")
    }

    /// "Recording should hide the main window": the window leaves the screen when a recording
    /// starts, and comes back when it stops. A window that was closed stays closed.
    func testARecordingHidesTheWindowAndTheStopBringsItBack() throws {
        let controller = SessionsWindow(root: root, syncQueueURL: nil, live: false)
        let window = try XCTUnwrap(controller.window)
        defer { window.orderOut(nil) }
        window.orderFront(nil)
        XCTAssertTrue(window.isVisible)
        controller.hideForRecording()
        XCTAssertFalse(window.isVisible, "not in the video")
        controller.restoreAfterRecording()
        XCTAssertTrue(window.isVisible, "back after the stop")
        controller.restoreAfterRecording()
        XCTAssertTrue(window.isVisible, "a second stop changes nothing")

        window.orderOut(nil)
        controller.hideForRecording()
        controller.restoreAfterRecording()
        XCTAssertFalse(window.isVisible, "a closed window does not open at the stop")
    }

    /// macOS says "has visible windows" for a window on another desktop, and for the pen bar
    /// alone. The click on the Dock icon did nothing then.
    func testAClickOnTheDockIconAlwaysAsksForTheSessions() {
        let menu = MainMenu.shared
        let oldRoot = menu.sessionsRoot, oldOpen = AppHooks.openSessions
        defer { menu.sessionsRoot = oldRoot; AppHooks.openSessions = oldOpen }
        var asked: [URL] = []
        let root = self.root!
        menu.sessionsRoot = { root }
        AppHooks.openSessions = { asked.append($0) }
        let delegate = AppDelegate()
        XCTAssertFalse(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: true), "Annotate did it: AppKit does nothing more")
        XCTAssertFalse(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false))
        XCTAssertEqual(asked, [root, root])
    }

    /// A start of Annotate showed no window: it came with a second click on the Dock icon.
    func testAStartShowsTheWindowUnlessThePersonAskedForNone() {
        XCTAssertTrue(StartWindow().shows(environment: [:]), "a normal start shows the sessions")
        XCTAssertFalse(StartWindow(hidden: true).shows(environment: [:]), "started hidden")
        XCTAssertFalse(StartWindow(loginItem: true).shows(environment: [:]), "started by macOS at login")
        XCTAssertFalse(StartWindow(isDefaultLaunch: false).shows(environment: [:]), "started to do something else")
        XCTAssertFalse(StartWindow(onboardingOpen: true).shows(environment: [:]), "onboarding is the window then")
        XCTAssertFalse(StartWindow().shows(environment: ["ANNOTATE_NO_START_WINDOW": "1"]), "the launch test of a build shows nothing")
        XCTAssertTrue(StartWindow().shows(environment: ["ANNOTATE_NO_START_WINDOW": "0"]))
    }

    /// What a start costs: the window with its first frame, then with the list. The first window
    /// of a process pays for SwiftUI and the fonts once; run this test alone for that number.
    func testTheWindowOfAStartDrawsWithinBudget() async throws {
        func open(_ name: String) async -> (frame: Double, list: Double) {
            let start = Date()
            let window = SessionsWindow(root: root, syncQueueURL: nil, live: false)
            let host = window.window?.contentView
            host?.layoutSubtreeIfNeeded()
            host?.display()
            let frame = Date().timeIntervalSince(start) * 1000
            await window.library.refresh()
            host?.layoutSubtreeIfNeeded()
            host?.display()
            let list = Date().timeIntervalSince(start) * 1000
            print(String(format: "Interaction window at start, %@: first frame %.1f ms, with the list %.1f ms", name, frame, list))
            window.close()
            return (frame, list)
        }
        _ = await open("first in this process")
        let warm = await open("warm")
        XCTAssertLessThan(warm.frame, Self.interactionBudgetMs, "the first frame of the window")
        XCTAssertLessThan(warm.list, Self.interactionBudgetMs, "the window with its list")
    }

    func testTheWindowOpensWithinBudget() async throws {
        // The app builds the window once, after launch (SessionsWindow.prewarm), and
        // reuses it. An open then reads the folder and draws the list.
        _ = Self.host(SessionsRootView(state: await openState()))
        let state = makeState()
        let host = Self.host(SessionsRootView(state: state))
        let start = Date()
        await state.library.refresh()
        host.layoutSubtreeIfNeeded()
        host.display()
        let ms = Date().timeIntervalSince(start) * 1000
        print("Window open: \(Int(ms)) ms")
        XCTAssertLessThan(ms, Self.interactionBudgetMs, "the library took \(Int(ms)) ms")
        XCTAssertEqual(state.library.hits.count, 5)
        XCTAssertNil(state.review, "no session opens by itself")
    }

    /// A read of the folder that a newer read or a search overtakes still brings the counts up to date.
    func testAnOvertakenRefreshStillBringsTheListUpToDate() async throws {
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil), defaults: defaults)
        for _ in 0..<10 {
            await library.refresh()
            let before = library.allEntries.count
            XCTAssertEqual(library.count(.all), before)
            let gone = try XCTUnwrap(library.allEntries.last).folder, away = tempFolder().appendingPathComponent(gone.lastPathComponent)
            try FileManager.default.moveItem(at: gone, to: away)
            let first = Task { await library.refresh() }, second = Task { await library.refresh() }
            await first.value
            XCTAssertEqual(library.count(.all), before - 1, "the first read ended with old counts")
            XCTAssertEqual(library.hits.count, before - 1)
            await second.value
            try FileManager.default.moveItem(at: away, to: gone)
        }
    }

    func testAClickShowsOneSessionAndNothingElse() async throws {
        let state = await libraryState()
        try snap(state, "library")
        let first = try XCTUnwrap(state.library.visible.first)
        await state.open(id: first.entry.id)
        let review = try XCTUnwrap(state.review)
        XCTAssertTrue(state.isSessionOpen)
        XCTAssertEqual(review.entry.displayTitle, "Q4 forecast review")
        XCTAssertEqual(review.entry.people.count, 3)
        XCTAssertEqual(review.review.markers.count, 4)
        XCTAssertEqual(review.tab, .summary)
        try await Task.sleep(for: .milliseconds(400))
        try snap(state, "session-summary")
        review.tab = .transcript
        review.seek(toMs: 95_000)
        try snap(state, "session-transcript")
        review.tab = .moments
        try snap(state, "session-moments")
        state.closeSession()
        XCTAssertNil(state.review)
        XCTAssertEqual(state.library.selection, first.entry.id, "Back keeps the place in the list")
    }

    func testNarrowWindowPutsThePanelBelow() async throws {
        let state = await openState()
        try await Task.sleep(for: .milliseconds(300))
        try snap(state, "session-narrow", size: CGSize(width: 840, height: 820))
        state.closeSession()
        state.showSidebar = false
        try snap(state, "library-rail", size: CGSize(width: 1000, height: 720))
    }

    func testDrawingsWithNoRecordingShowLarge() async throws {
        let state = await libraryState()
        let entry = try XCTUnwrap(state.library.library.entries.first { !$0.hasRecording && $0.moments > 0 })
        XCTAssertTrue(entry.titleSource.isAutomatic)
        XCTAssertFalse(entry.displayTitle.lowercased().contains("untitled"))
        await state.open(entry)
        XCTAssertNil(state.review?.player)
        XCTAssertEqual(state.review?.tab, .moments)
        try await Task.sleep(for: .milliseconds(300))
        try snap(state, "session-drawing-only")
    }

    func testShortClipsFoldAway() async throws {
        let state = await libraryState()
        let library = state.library
        library.hideShorterThanMs = 60_000
        XCTAssertEqual(library.short.count, 1)
        XCTAssertEqual(library.visible.count, 4)
        XCTAssertFalse(library.rowIds.contains(library.short[0].entry.id))
        library.showShort = true
        XCTAssertTrue(library.rowIds.contains(library.short[0].entry.id))
        try snap(state, "library-short-clips")
        // A pin takes a clip out of the fold, and so does "show every one".
        let id = library.short[0].entry.id
        library.togglePin(id)
        XCTAssertTrue(library.short.isEmpty)
        library.togglePin(id)
        library.hideShorterThanMs = 0
        XCTAssertEqual(library.visible.count, 5)
    }

    func testRenameWinsAndIsFast() async throws {
        let state = await openState()
        let host = Self.host(SessionsRootView(state: state))
        let entry = try XCTUnwrap(state.review?.entry)
        await measure("rename", host) {
            state.rename(entry, to: "Budget talk with Dana")
            for _ in 0..<400 where state.review?.entry.displayTitle != "Budget talk with Dana" { try? await Task.sleep(for: .milliseconds(1)) }
        }
        XCTAssertEqual(state.review?.entry.displayTitle, "Budget talk with Dana")
        XCTAssertEqual(state.review?.entry.titleSource, .given)
        XCTAssertEqual(try SessionStore.load(folder: entry.folder).title, "Budget talk with Dana")
    }

    func testScopesSortAndPins() async throws {
        let state = await libraryState()
        let library = state.library
        library.hideShorterThanMs = 60_000
        XCTAssertEqual(library.count(.pinned), 0)

        // People in the sidebar come from the meetings. A person scope keeps their sessions only.
        let people = LibraryOrganizer.people(library.allEntries)
        XCTAssertTrue(people.contains { $0.name == "Dana Ruiz" })
        XCTAssertTrue(people.contains { $0.name == "Sam" }, "an email alone still reads as a name")
        library.organizer.scope = .person("Ari Cole")
        XCTAssertEqual(library.visible.map(\.entry.displayTitle), ["Design crit"])
        XCTAssertEqual(library.selectedEntry?.displayTitle, "Design crit")

        library.organizer.scope = .all
        library.organizer.sort = .longest
        XCTAssertEqual(library.visible.map(\.entry.durationMs), library.visible.map(\.entry.durationMs).sorted { ($0 ?? 0) > ($1 ?? 0) })
        library.organizer.sort = .title

        // A pin survives a new model on the same defaults.
        let id = try XCTUnwrap(library.visible.last?.entry.id)
        library.togglePin(id)
        XCTAssertEqual(library.count(.pinned), 1)
        let again = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil), defaults: defaults)
        XCTAssertTrue(again.isPinned(id))
        library.organizer.scope = .pinned
        XCTAssertEqual(library.visible.map(\.entry.id), [id])

        // The made-up people and topics of the agent demo are not the person's own.
        let demo = library.allEntries.map { e -> LibraryEntry in
            var e = e
            e.isDemo = true
            return e
        }
        XCTAssertTrue(LibraryOrganizer.people(demo).isEmpty, "the sidebar leaves out the people of the demo")
        XCTAssertTrue(LibraryOrganizer.topics(demo).isEmpty, "the sidebar leaves out the topics of the demo")

        // "Today" is in "Last 7 days", and "With moments" is a filter under the search: neither is a row.
        XCTAssertFalse(LibraryOrganizer.Scope.sidebar.contains(.today))
        XCTAssertFalse(LibraryOrganizer.Scope.sidebar.contains(.moments))
        XCTAssertTrue(LibraryOrganizer.Scope.smart.contains(.moments), "the filter still has its count")

        // A pinned topic stays pinned for a new model on the same defaults.
        XCTAssertFalse(library.isPinned(topic: "Budget"))
        library.togglePin(topic: "Budget")
        XCTAssertTrue(LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil), defaults: defaults).isPinned(topic: "Budget"))
        library.togglePin(topic: "Budget")
        XCTAssertFalse(library.isPinned(topic: "Budget"))
    }

    func testMeetingsSwitchShowsCallsAndInvites() async throws {
        let state = makeState(calendar: FakeCalendarAccess())
        let library = state.library
        await library.refresh()
        let soon = UTCStamp(date: Date().addingTimeInterval(2 * 3600)), past = UTCStamp(date: Date().addingTimeInterval(-30 * 3600))
        func event(_ id: String, _ title: String, _ start: UTCStamp) -> String {
            """
            {"id":"\(id)","summary":"\(title)","start":{"dateTime":"\(start.rfc3339)"},"end":{"dateTime":"\(start.advanced(byMilliseconds: 1_800_000).rfc3339)"},
             "hangoutLink":"https://meet.google.com/abc-defg-hij","attendees":[{"email":"me@example.com","self":true,"responseStatus":"accepted"},
             {"email":"kim.ng@example.com","responseStatus":"accepted"},{"email":"jo@example.com","displayName":"Jo Silva","responseStatus":"tentative"}]}
            """
        }
        let json = "{\"items\":[\(event("n1", "Roadmap with Kim", soon)),\(event("p1", "Vendor intro", past))]}"
        state.calendar.fetch = { _ in (Data(json.utf8), 200) }
        state.calendar.loadAgenda(force: true)
        await state.calendar.agendaLoaded()
        XCTAssertEqual(library.upcoming.map(\.title), ["Roadmap with Kim"])
        XCTAssertEqual(library.missed.map(\.title), ["Vendor intro"])
        XCTAssertEqual(library.comingUp.count, 1, "the next meeting shows in the whole library too")
        XCTAssertFalse(library.groups.flatMap(\.items).contains { if case .invite = $0 { return true } else { return false } })

        library.meetingsOnly = true
        XCTAssertTrue(library.visible.allSatisfy(\.entry.isMeeting))
        XCTAssertTrue(library.groups.flatMap(\.items).contains { if case .invite(let i) = $0 { return i.title == "Vendor intro" } else { return false } })
        for hit in library.visible { _ = await PosterStore.shared.image(hit.entry) }
        try snap(state, "meetings")
        // Meetings search by the people who were invited.
        library.query = "kim"
        await library.pendingSearch?.value
        XCTAssertEqual(library.comingUp.map(\.title), ["Roadmap with Kim"])
        library.query = ""
        await library.pendingSearch?.value

        let invite = try XCTUnwrap(library.upcoming.first)
        await state.open(id: invite.id)
        XCTAssertEqual(state.invite?.title, "Roadmap with Kim")
        XCTAssertTrue(MeetingCalendar.inviteText(invite).contains("With Kim Ng, Jo Silva"))
        try keep(Self.png(Self.host(InviteCard(item: invite, state: state), size: CGSize(width: 340, height: 260), appearance: .aqua)), "invite-light.png")
    }

    func testGlobalSearchFindsEverything() async throws {
        let state = await libraryState()
        let search = state.search
        state.openSearch()
        XCTAssertTrue(search.isOpen)
        XCTAssertEqual(search.groups.map(\.title), ["Recent", "Actions"])
        try snap(state, "search-empty")

        search.text = "dana"
        await search.pending?.value
        XCTAssertEqual(search.groups.first?.title, "People")
        XCTAssertTrue(search.groups.contains { $0.title == "Sessions" })
        try snap(state, "search-person")

        search.text = "hosting costs doubled"
        await search.pending?.value
        let said = try XCTUnwrap(search.groups.first { $0.title == "Said" })
        XCTAssertEqual(said.rows.first?.title, "Hosting costs doubled since October.")
        try snap(state, "search-said")

        search.text = "dark"
        await search.pending?.value
        XCTAssertEqual(Set(search.groups.map(\.title)), ["Settings", "Actions"])
        try snap(state, "search-settings")

        search.text = "xylophone"
        await search.pending?.value
        XCTAssertTrue(search.groups.isEmpty)
        XCTAssertEqual(search.announcement, "No results")
        try snap(state, "search-nothing")

        // Return opens the line in its session, at its time.
        search.text = "hosting costs doubled"
        await search.pending?.value
        search.selected = search.groups.first { $0.title == "Said" }?.rows.first?.id
        search.choose()
        for _ in 0..<200 where state.review == nil { try await Task.sleep(for: .milliseconds(5)) }
        let review = try XCTUnwrap(state.review)
        XCTAssertFalse(search.isOpen)
        XCTAssertEqual(review.activeLine.map { review.review.transcript[$0].text }, "Hosting costs doubled since October.")
    }

    /// Return in the panel opens the search page with every result; the filters write their words.
    func testReturnOpensTheSearchPage() async throws {
        let state = await libraryState()
        let search = state.search
        state.openSearch()
        search.text = "hosting costs doubled"
        await search.pending?.value
        XCTAssertEqual(search.pageRow?.id, "page")
        XCTAssertEqual(search.selected, "page", "Return opens the search page unless the person picks a row")
        XCTAssertEqual(search.groups.first { $0.title == "Said" }?.rows.first?.title, "Hosting costs doubled since October.")
        try snap(state, "search-page-row")

        search.choose()
        XCTAssertFalse(search.isOpen)
        XCTAssertEqual(state.page, .search)
        await state.searchPage.pending?.value
        XCTAssertEqual(state.searchPage.text, "hosting costs doubled")
        XCTAssertNil(state.searchPage.pageRow, "the page has no row that opens itself")
        XCTAssertTrue(state.searchPage.groups.contains { $0.title == "Said" })
        try snap(state, "search-page")

        // A hit on the screen says where it was.
        state.searchPage.text = "docs"
        await state.searchPage.pending?.value
        if let screen = state.searchPage.groups.first(where: { $0.title == "On screen" }) {
            XCTAssertTrue(screen.rows.allSatisfy { $0.detail?.hasPrefix("On screen in “") == true })
        }

        XCTAssertEqual(GlobalSearch.toggle("is:meeting", in: "budget"), "budget is:meeting ")
        XCTAssertEqual(GlobalSearch.toggle("is:meeting", in: "budget is:meeting "), "budget ")
        XCTAssertTrue(GlobalSearch.has("has:moments", in: "has:moments "))
        XCTAssertEqual(GlobalSearch.toggle("after:7d", in: ""), "after:7d ")
    }

    // Every settings pane as a page of the window, in both looks. The panes are in two
    // tests, so that the two halves run side by side.

    func testSettingsArePagesOfTheWindow() async throws {
        try await snapSettingsPanes(half: 0)
    }

    func testTheOtherSettingsPanesArePagesOfTheWindow() async throws {
        try await snapSettingsPanes(half: 1)
    }

    private func snapSettingsPanes(half: Int) async throws {
        let state = await libraryState()
        for (index, pane) in SettingsWindow.Pane.allCases.enumerated() where index % 2 == half {
            state.show(.settings(pane))
            XCTAssertEqual(state.page, .settings(pane))
            try snap(state, "settings-\(pane.rawValue)")
        }
        // Every entry of the search index names a pane that exists, and has a title once.
        XCTAssertEqual(Set(SettingsIndex.entries.map(\.title)).count, SettingsIndex.entries.count)
        XCTAssertEqual(Set(SettingsIndex.entries.map(\.pane)), Set(SettingsWindow.Pane.allCases))
    }

    func testTheDictionaryIsAPageOfTheWindow() async throws {
        let folder = tempFolder()
        let store = DictionaryStore(url: folder.appendingPathComponent("dictionary.json"))
        let now = try XCTUnwrap(UTCStamp("2026-12-17T05:00:00.000Z"))
        try store.update { d in
            _ = try d.add("kubectl", kind: .code, soundsLike: ["cube cuddle"], by: .person, now: now)
            _ = try d.add("Dana Ruiz", kind: .person, by: .person, now: now)
            _ = try d.add("Rummage", kind: .product, by: .agent("Claude Code"), now: now)
            for s in ["s1", "s2"] {
                for w in ["OpenRouter", "Parakeet"] { _ = d.observe(.init(text: w, kind: .product, source: .screen, session: s), now: now) }
            }
        }
        let state = makeState(dictionary: store)
        await state.library.refresh()
        await state.dictionary.refresh()
        state.show(.dictionary)
        XCTAssertEqual(state.dictionary.activeCount, 3)
        XCTAssertEqual(state.dictionary.newCount, 2)
        try snap(state, "dictionary")
        state.dictionary.tab = .new
        try snap(state, "dictionary-new")
        state.dictionary.tab = .agents
        try snap(state, "dictionary-agents")
    }

    func testTheLineOfAWordSaysWhereItCameFrom() throws {
        let now = try XCTUnwrap(UTCStamp("2026-12-17T05:00:00.000Z"))
        var d = SmartDictionary()
        _ = try d.add("kubectl", kind: .code, by: .person, now: now)
        _ = try d.add("Rummage", kind: .product, by: .agent("Claude Code"), now: now)
        for s in ["s1", "s2"] { _ = d.observe(.init(text: "OpenRouter", kind: .product, source: .screen, session: s), now: now) }
        func line(_ word: String) throws -> String {
            DictionaryRows.facts(try XCTUnwrap(d.terms.first { $0.text == word }), day: "Yesterday")
        }
        XCTAssertEqual(try line("kubectl"), "Added by you · Yesterday")
        XCTAssertEqual(try line("Rummage"), "Added by Claude Code · Yesterday", "a word of an agent reads like a word of the person")
        XCTAssertEqual(try line("OpenRouter"), "Seen in window titles 2 times · Yesterday")
        XCTAssertEqual(DictionaryRows.origin(.screen, count: 1), "Seen in window titles")
    }

    /// The text for agents has the exact place of a drawing. The window says it in words.
    func testTheWindowSaysWhereADrawingIsWithoutNumbers() async throws {
        let state = await openState()
        let review = try XCTUnwrap(state.review).review
        let strokes = try XCTUnwrap(review.markers.first { !$0.moment.strokes.isEmpty }).moment.strokes
        XCTAssertTrue(SessionMarkdown.describeInk(strokes).contains("%"), "agents keep the numbers")
        let words = SessionsStyle.drawing(strokes)
        XCTAssertTrue(words.contains("stroke") && words.contains(" in the "), words)
        XCTAssertFalse(words.contains("%") || words.contains("(") || words.hasSuffix(" "), words)
        XCTAssertEqual(SessionsStyle.drawing([]), "No drawing")
    }

    /// The sidebar is longer than a small window. The row of the page that shows is in view,
    /// also when the search or a key opened the page.
    func testTheSidebarKeepsTheSelectedRowInView() async throws {
        let state = await libraryState()
        let host = Self.host(SessionsRootView(state: state), size: CGSize(width: 1000, height: 600))
        let list = try XCTUnwrap(Self.scrollViews(host).first { $0.convert($0.bounds, to: host).maxX <= SessionsMetrics.sidebarWidth + 1 })
        let end = try XCTUnwrap(list.documentView).frame.height - list.contentView.bounds.height
        XCTAssertGreaterThan(end, 100, "the list must be longer than the window for this test")
        XCTAssertEqual(list.contentView.bounds.minY, 0, accuracy: 1)

        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
        }
        let last = try XCTUnwrap(SettingsWindow.Pane.allCases.last)
        state.show(.settings(last))
        try await settle()
        XCTAssertGreaterThan(list.contentView.bounds.minY, end - 20, "the last row is in view")
        try keep(Self.png(host), "sidebar-last-row-dark.png")

        state.show(scope: .all)
        try await settle()
        XCTAssertLessThan(list.contentView.bounds.minY, 20, "the first row is in view again")
    }

    static func scrollViews(_ view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
    }

    func testGuideCardsAndHighlights() async throws {
        let state = await libraryState()
        for step in Guide.Step.allCases {
            state.guide = Guide(step: step)
            try snap(state, "guide-\(step.rawValue + 1)-\(step)")
        }
        let guide = Guide()
        guide.back()
        XCTAssertEqual(guide.step, .record)
        var steps = 1
        while guide.next() { steps += 1 }
        XCTAssertEqual(steps, Guide.Step.allCases.count)
    }

    func testShareAndAgentPanels() async throws {
        let state = await openState()
        let entry = try XCTUnwrap(state.review?.entry)
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            try keep(Self.png(Self.host(SharePanel(entry: entry, onConnect: {}, onClose: {}), size: CGSize(width: 316, height: 430), appearance: look)), "share-\(name).png")
            let codex = LocalAgentProvider(.codex)
            let ask = ConsentSheet(request: ConsentRequest(provider: .codex, destination: codex.destination, privacyLine: codex.privacyLine), state: state)
            let host = Self.host(ask, size: CGSize(width: 540, height: 640), appearance: look)
            XCTAssertLessThanOrEqual(host.fittingSize.height, 640, "the picture shows the whole sheet")
            try keep(Self.png(host), "consent-\(name).png")
            let once = ConsentSheet(request: ConsentRequest(provider: .codex, destination: codex.destination, privacyLine: codex.privacyLine, only: entry), state: state)
            try keep(Self.png(Self.host(once, size: CGSize(width: 540, height: 600), appearance: look)), "consent-once-\(name).png")
        }
        SessionActions.copyPath(entry)
        XCTAssertEqual(Clipboard.board.string(forType: .string), entry.folder.path)
        let notes = SessionActions.notes(entry)
        XCTAssertTrue(notes.hasPrefix("Q4 forecast review\n"))
        XCTAssertTrue(notes.contains("With Dana Ruiz, Lee Park, Sam"))
    }

    func testKeysWorkWithoutAMouse() async throws {
        let window = SessionsWindow(root: root, syncQueueURL: nil, live: false)
        await window.library.refresh()
        let state = window.state
        let first = try XCTUnwrap(window.library.selection)
        XCTAssertTrue(window.handle(Self.key(125, "\u{F701}")))   // down
        XCTAssertNotEqual(window.library.selection, first)
        XCTAssertTrue(window.handle(Self.key(126, "\u{F700}")))   // up
        XCTAssertTrue(window.handle(Self.key(126, "\u{F700}")))   // up at the top stays
        XCTAssertEqual(window.library.selection, first)

        XCTAssertTrue(window.handle(Self.key(40, "k", [.command])))
        XCTAssertTrue(state.search.isOpen)
        let row = state.search.selected
        XCTAssertTrue(window.handle(Self.key(125, "\u{F701}")))
        XCTAssertNotEqual(state.search.selected, row)
        XCTAssertTrue(window.handle(Self.key(19, "2", [.command])))   // second group
        XCTAssertEqual(state.search.selected, state.search.groups[1].rows.first?.id)
        XCTAssertTrue(window.handle(Self.key(53, "\u{1B}")))
        XCTAssertFalse(state.search.isOpen)

        XCTAssertTrue(window.handle(Self.key(36, "\r")))             // Return opens
        for _ in 0..<200 where state.review == nil { try await Task.sleep(for: .milliseconds(5)) }
        let review = try XCTUnwrap(state.review)
        XCTAssertTrue(window.handle(Self.key(124, "\u{F703}")))      // right arrow
        XCTAssertEqual(review.currentMs, 5_000)
        XCTAssertTrue(window.handle(Self.key(123, "\u{F702}")))      // left arrow
        XCTAssertEqual(review.currentMs, 0)
        XCTAssertTrue(window.handle(Self.key(8, "c")))
        XCTAssertTrue(review.showCaptions)
        XCTAssertTrue(window.handle(Self.key(3, "f", [.command])))
        XCTAssertEqual(state.focus, .transcript)
        XCTAssertEqual(review.tab, .transcript)
        XCTAssertTrue(window.handle(Self.key(53, "\u{1B}")))         // Esc leaves the field, then the session
        XCTAssertNil(state.focus)
        XCTAssertTrue(window.handle(Self.key(8, "c", [.command, .option])))
        XCTAssertEqual(Clipboard.board.string(forType: .string), review.entry.folder.path)
        XCTAssertTrue(window.handle(Self.key(53, "\u{1B}")))
        XCTAssertFalse(state.isSessionOpen)
        XCTAssertFalse(window.handle(Self.key(0, "a")))
        window.close()
    }

    func testTheWindowButtonsSitInTheHeaderRow() throws {
        let window = try XCTUnwrap(SessionsWindow(root: root, syncQueueURL: nil, live: false).window)
        func check(_ when: String) throws {
            let frame = try XCTUnwrap(window.standardWindowButton(.closeButton)?.superview?.superview?.superview)
            for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
                let button = try XCTUnwrap(window.standardWindowButton(kind))
                let r = button.convert(button.bounds, to: frame)
                XCTAssertEqual(frame.bounds.height - r.midY, SessionsMetrics.header / 2, accuracy: 1, when)
                XCTAssertEqual(r.minX, WindowButtons.left + CGFloat(i) * WindowButtons.step, accuracy: 1, when)
                XCTAssertLessThan(r.maxX, SessionsMetrics.windowButtons)
            }
        }
        try check("at the start")
        window.setFrame(NSRect(x: 0, y: 0, width: 1000, height: 640), display: true)
        window.layoutIfNeeded()
        try check("after a resize")
        window.close()
    }

    func testAppIconRenders() throws {
        let image = try XCTUnwrap(AppIconArt.image(size: 256))
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        try keep(try XCTUnwrap(rep.representation(using: .png, properties: [:])), "app-icon.png")
    }

    func testListSearchOpensAtTheLine() async throws {
        let state = await libraryState()
        state.library.query = "hosting doubled"
        await state.library.pendingSearch?.value
        let hit = try XCTUnwrap(state.library.visible.first)
        XCTAssertEqual(state.library.visible.count, 1)
        XCTAssertEqual(hit.place, .transcript)
        try snap(state, "library-search")
        await state.open(id: hit.entry.id, atMs: hit.offsetMs)
        let review = try XCTUnwrap(state.review)
        XCTAssertEqual(review.currentMs, hit.offsetMs)
        XCTAssertEqual(review.activeLine.map { review.review.transcript[$0].text }, "Hosting costs doubled since October.")
    }

    func testFollowAndTranscriptSearch() async throws {
        let state = await openState()
        let review = try XCTUnwrap(state.review)
        review.seek(toMs: 95_000)
        XCTAssertNotNil(review.activeLine)
        review.follow = false
        review.transcriptQuery = "forecast"
        XCTAssertFalse(review.matches.isEmpty)
        let line = try XCTUnwrap(review.nextMatch())
        XCTAssertTrue(review.follow)
        XCTAssertEqual(review.currentMs, review.review.transcript[line].offsetMs)
    }

    func testMomentAndAgentCopy() async throws {
        let state = await openState()
        let review = try XCTUnwrap(state.review)
        review.copyMoment(review.review.markers[0])
        let text = try XCTUnwrap(Clipboard.board.string(forType: .string))
        XCTAssertTrue(text.contains("moment 1"))
        XCTAssertTrue(text.contains(".png"))
    }

    func testEmptyLibraryRenders() async throws {
        let state = makeState(tempFolder())
        await state.library.refresh()
        XCTAssertTrue(state.library.hits.isEmpty)
        try snap(state, "library-empty")
    }

    func testCalendarJoinsEventsWithSessions() async throws {
        let state = makeState(calendar: FakeCalendarAccess())
        let library = state.library
        await library.refresh()
        let q4 = try XCTUnwrap(library.library.entries.first { $0.title == "Q4 forecast review" })
        // One event at the time of the newest session, one not recorded an hour later.
        let start = q4.startedAt.advanced(byMilliseconds: -5 * 60_000), later = q4.startedAt.advanced(byMilliseconds: 3_600_000)
        let json = """
        {"items":[{"id":"e1","summary":"Q4 forecast review","start":{"dateTime":"\(start.rfc3339)"},
                   "end":{"dateTime":"\(start.advanced(byMilliseconds: 3_000_000).rfc3339)"}},
                  {"id":"e2","summary":"1:1 with Dana","start":{"dateTime":"\(later.rfc3339)"},
                   "end":{"dateTime":"\(later.advanced(byMilliseconds: 1_800_000).rfc3339)"},
                   "hangoutLink":"https://meet.google.com/abc-defg-hij"}]}
        """
        state.calendar.fetch = { _ in (Data(json.utf8), 200) }
        // Show the week of the session.
        while state.calendar.days.last.map({ $0.addingTimeInterval(86_400) <= q4.startedAt.date }) == true { state.calendar.move(weeks: 1) }
        while state.calendar.weekStart > q4.startedAt.date { state.calendar.move(weeks: -1) }
        await state.calendar.load(force: true)
        XCTAssertEqual(state.calendar.status, .ready)
        let recorded = try XCTUnwrap(state.calendar.items.first { $0.eventId == "e1" })
        XCTAssertEqual(recorded.sessionIds, [q4.id])
        XCTAssertEqual(state.calendar.items.first { $0.eventId == "e2" }?.isRecorded, false)

        state.show(.calendar)
        try snap(state, "calendar")
        state.openFromCalendar(q4.id)
        for _ in 0..<200 where state.review == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(state.review?.entry.id, q4.id)
        state.closeSession()
        XCTAssertEqual(state.page, .calendar, "Back returns to the calendar")
    }

    func testTheCalendarOpensAtTheWorkDay() async throws {
        let hour = CalendarWeekView.openingHour
        XCTAssertEqual(hour([], nil, 13), 7, "an empty week opens at 7")
        XCTAssertEqual(hour([9, 14], nil, 13), 7)
        XCTAssertEqual(hour([9, 5], nil, 13), 5, "an early meeting is in view")
        XCTAssertEqual(hour([0, 14], nil, 13), 7, "a recording at midnight does not move the day")
        XCTAssertEqual(hour([9], 17, 8), 11, "now, and the next hour, are in view in a low window")
        XCTAssertEqual(hour([9], 2, 13), 2, "now is in view at night")
        XCTAssertEqual(hour([9], 23, 13), 11)
        XCTAssertEqual(hour([], nil, 0), 7, "a page with no size yet")

        // The page itself: it was always at midnight.
        let state = makeState(calendar: FakeCalendarAccess(connected: false))
        await state.library.refresh()
        state.show(.calendar)
        for size in [CGSize(width: 1320, height: 820), CGSize(width: 820, height: 560)] {
            let host = Self.host(SessionsRootView(state: state), size: size)
            func scroll(_ view: NSView) -> NSScrollView? {
                if let s = view as? NSScrollView, s.documentView?.frame.height == 52 * 24 { return s }
                return view.subviews.lazy.compactMap(scroll).first
            }
            if Calendar.current.component(.hour, from: Date()) >= 7 {
                XCTAssertGreaterThan(try XCTUnwrap(scroll(host)).documentVisibleRect.minY, 0, "the first frame is not at midnight, \(size)")
            }
            let clock = Calendar.current.dateComponents([.hour, .minute], from: Date())
            let now = CGFloat(clock.hour! * 60 + clock.minute!) / 60 * 52
            var seen = CGRect.zero
            for _ in 0..<100 {
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
                seen = try XCTUnwrap(scroll(host), "the hours are in a scroll view").documentVisibleRect
                if seen.minY > 0 { break }
            }
            XCTAssertTrue(seen.minY <= now && now <= seen.maxY, "now (\(now)) is in view: \(seen)")
            if clock.hour! >= 7 { XCTAssertGreaterThanOrEqual(seen.minY, 7 * 52 - 10, "not at midnight, \(size)") }
        }
    }

    func testDaysAgoCountsTheDaysOfTheCalendar() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        func day(_ d: Int, _ h: Int) throws -> Date { try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h))) }
        func text(_ from: Date, _ now: Date) -> String { SessionsStyle.daysAgo(UTCStamp(date: from), now: now, calendar: calendar) }
        XCTAssertEqual(text(try day(17, 9), try day(17, 22)), "today")
        XCTAssertEqual(text(try day(16, 22), try day(17, 9)), "yesterday", "11 hours ago, but the day before")
        XCTAssertEqual(text(try day(16, 1), try day(17, 23)), "yesterday")
        XCTAssertEqual(text(try day(5, 23), try day(17, 1)), "12 days ago")
        XCTAssertEqual(text(try day(18, 9), try day(17, 9)), "today", "a clock that is ahead")
    }

    func testCalendarWithoutConnectionShowsSessions() async throws {
        let state = makeState(calendar: FakeCalendarAccess(connected: false))
        await state.library.refresh()
        await state.calendar.load()
        XCTAssertEqual(state.calendar.status, .notConnected)
        XCTAssertTrue(state.calendar.items.allSatisfy { $0.eventId == nil && $0.isRecorded })
        state.calendar.loadAgenda(force: true)
        await state.calendar.agendaLoaded()
        XCTAssertEqual(state.calendar.agendaStatus, .notConnected)
        state.library.meetingsOnly = true
        try snap(state, "meetings-not-connected")
    }

    func testALockedSignInAsksForAnOKNotForANewConnection() async throws {
        let lock = SignInLock(answer: false)
        let state = makeState(calendar: FakeCalendarAccess(lock: lock))
        await state.library.refresh()
        state.calendar.fetch = { _ in (Data(#"{"items":[]}"#.utf8), 200) }
        await state.calendar.load()
        XCTAssertEqual(state.calendar.status, .locked, "a sign-in that waits for an OK is not 'not connected'")
        state.calendar.loadAgenda(force: true)
        await state.calendar.agendaLoaded()
        XCTAssertEqual(state.calendar.agendaStatus, .locked)
        var asked = await lock.asked
        XCTAssertEqual(asked, 0, "only a click asks")
        state.library.meetingsOnly = true
        try snap(state, "meetings-needs-ok")
        state.show(.calendar)
        try snap(state, "calendar-needs-ok")

        // "Not now": the page still shows the Allow button.
        state.calendar.allow()
        for _ in 0..<100 where state.calendar.asking { try await Task.sleep(for: .milliseconds(10)) }
        asked = await lock.asked
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(state.calendar.status, .locked)

        // Yes: the meetings load, with no new sign-in at Google.
        await lock.set(answer: true)
        state.calendar.allow()
        for _ in 0..<100 where state.calendar.status != .ready { try await Task.sleep(for: .milliseconds(10)) }
        await state.calendar.agendaLoaded()
        XCTAssertEqual(state.calendar.status, .ready)
        XCTAssertEqual(state.calendar.agendaStatus, .ready)
        let connects = await lock.connects
        XCTAssertEqual(connects, 0, "Allow is not a new connection")
    }

    func testStorageAsksForTheOKBeforeItSyncs() async throws {
        let lock = SignInLock(answer: false)
        let fake = FakeStorage(lock: lock)
        let state = makeState(storage: fake)
        await state.library.refresh()
        await state.storage.load()
        XCTAssertEqual(state.storage.signIn, .needsOK)
        var calls = await fake.calls.value
        XCTAssertEqual(calls, [], "opening the page asks nothing")
        state.show(.storage)
        try snap(state, "storage-needs-ok")
        func settled() async throws {
            try await Task.sleep(for: .milliseconds(10))
            for _ in 0..<200 where state.storage.busy["sync"] != nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        // "Sync now" asks first. "Not now": nothing runs, and the page says why.
        state.storage.syncAll()
        try await settled()
        calls = await fake.calls.value
        XCTAssertEqual(calls, ["allow"])
        XCTAssertEqual(state.storage.notice, "Nothing was synced. Annotate needs your OK to read its Google sign-in.")
        XCTAssertEqual(state.storage.signIn, .needsOK)

        // Yes: the same question, then the sync, and the count is what reached Drive.
        await lock.set(answer: true)
        state.storage.syncAll()
        try await settled()
        calls = await fake.calls.value
        XCTAssertEqual(calls, ["allow", "allow", "sync 1"])
        XCTAssertEqual(state.storage.notice, "Synced 2 sessions.")
        XCTAssertEqual(state.storage.signIn, .ok)

        // With the OK given, "Sync now" asks nothing. The session of before is in Drive now,
        // so the run has no folder to send.
        XCTAssertTrue(state.storage.unsynced.isEmpty)
        state.storage.syncAll()
        try await settled()
        calls = await fake.calls.value
        XCTAssertEqual(calls, ["allow", "allow", "sync 1", "sync 0"])
    }

    /// The pages took their narrow form from their own width, one update later. A wide page is
    /// never narrower than its content (764 pt for Storage with these numbers), and the narrow form
    /// began under 760: in the smallest window the page stayed wide and ran out of the window.
    func testStorageAndTheDictionaryFitTheSmallestWindowInTheFirstFrame() async throws {
        let state = makeState(storage: FakeStorage(lock: SignInLock(), longNumbers: true))
        await state.library.refresh()
        await state.storage.load()
        XCTAssertEqual(state.storage.signIn, .needsOK)
        for (name, page) in [("storage", SessionsState.Page.storage), ("dictionary", .dictionary)] {
            state.show(page)
            for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                // A new window at the smallest size: no wait, no second layout.
                let host = Self.host(SessionsRootView(state: state), size: CGSize(width: 820, height: 560), appearance: appearance)
                let png = try Self.png(host)
                try keep(png, "\(name)-smallest-\(look).png")
                XCTAssertLessThanOrEqual(try Self.cutAtTheRight(png), 6, "\(name), \(look): the page runs out of the window at the right")
            }
            // A drag from a wide window: the frame after each step fits too.
            let host = Self.host(SessionsRootView(state: state))
            let window = try XCTUnwrap(host.window)
            for width in stride(from: CGFloat(1100), through: 820, by: -20) {
                window.setContentSize(NSSize(width: width, height: 560))
                host.layoutSubtreeIfNeeded()
                host.display()
                XCTAssertLessThanOrEqual(try Self.cutAtTheRight(try Self.png(host)), 6, "\(name) at \(width): the page runs out of the window at the right")
            }
        }
    }

    func testTheAllowButtonOfStorageSyncsWhatWaited() async throws {
        let lock = SignInLock()
        let fake = FakeStorage(lock: lock)
        let state = makeState(storage: fake)
        await state.storage.load()
        state.storage.allow()
        try await Task.sleep(for: .milliseconds(10))
        for _ in 0..<200 where state.storage.busy["sync"] != nil { try await Task.sleep(for: .milliseconds(10)) }
        let calls = await fake.calls.value
        XCTAssertEqual(calls, ["allow", "sync 0"])
        // Allow sends what waited. One session was never sent: the line says so, and the button reads "Sync 1 now".
        XCTAssertEqual(state.storage.notice, "Synced 1 session. 1 more is not in Drive yet.")
        XCTAssertEqual(state.storage.unsynced.map(\.sessionId), ["c"])
        XCTAssertEqual(state.storage.signIn, .ok)
        XCTAssertEqual(state.storage.report?.sessions.first { $0.sessionId == "d" }?.syncState, .done)
    }

    func testTheSyncLineCountsOnlyWhatReachedDrive() {
        XCTAssertEqual(SyncRun().message, "Everything is synced.")
        XCTAssertEqual(SyncRun(synced: 1).message, "Synced 1 session.")
        XCTAssertEqual(SyncRun(needOK: 2).message, "2 sessions wait for your OK to read the Google sign-in.")
        XCTAssertEqual(SyncRun(synced: 3, needOK: 1).message, "Synced 3 sessions. 1 session waits for your OK to read the Google sign-in.")
        XCTAssertEqual(SyncRun(synced: 1, waiting: 2, failed: 1).message,
                       "Synced 1 session. 2 sessions wait for the network or for Google. 1 session did not sync. Try again.")
    }

    func testStoragePage() async throws {
        let fake = FakeStorage()
        let state = makeState(storage: fake)
        await state.library.refresh()
        await state.storage.load()
        let report = try XCTUnwrap(state.storage.report)
        XCTAssertEqual(report.sessions.count, 3)
        XCTAssertEqual(state.storage.unsynced.map(\.sessionId), ["c"])
        state.show(.storage)
        try snap(state, "storage")

        state.storage.freeUpAll()
        for _ in 0..<100 where state.storage.notice == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(state.storage.notice, "Freed 1.2 GB. The files stay in Drive.")
        let calls = await fake.calls.value
        XCTAssertEqual(calls, ["auto"])
    }

    /// Moves the recording of the newest session "to Drive".
    private func offloadNewest(_ state: SessionsState) throws -> LibraryEntry {
        let entry = try XCTUnwrap(state.library.visible.first?.entry)
        let file = try XCTUnwrap(SessionStore.load(folder: entry.folder).recordings.first?.file)
        try FileManager.default.removeItem(at: entry.folder.appendingPathComponent(file))
        let manifest = #"{"files":{"\#(file)":{"fingerprint":{"size":1200000000,"modified_ms":0},"destination":"google","offloaded_at":"2026-12-17T06:00:00.000Z"}}}"#
        try Data(manifest.utf8).write(to: entry.folder.appendingPathComponent(OffloadManifest.fileName))
        return entry
    }

    func testARecordingInDriveOffersADownloadWhenItCannotStream() async throws {
        let state = await libraryState()
        let entry = try offloadNewest(state)
        await state.open(entry)
        let r = try XCTUnwrap(state.review)
        XCTAssertNil(r.player)
        XCTAssertEqual(r.offloadedRecording?.size, 1_200_000_000)
        r.tab = .summary
        try snap(state, "session-in-drive")
    }

    func testARecordingInDrivePlaysInParts() async throws {
        let video = try await SessionsDemo.video()
        let bytes = try Data(contentsOf: video), log = CallLog()
        let cache = RangeCache(name: "t", size: Int64(bytes.count), folder: tempFolder()) { range in
            await log.add("\(range.lowerBound)")
            return bytes.subdata(in: Int(range.lowerBound)..<Int(range.upperBound))
        }
        let state = makeState(storage: FakeStorage(cache: cache))
        await state.library.refresh()
        let entry = try offloadNewest(state)
        await state.open(entry)
        let r = try XCTUnwrap(state.review)
        XCTAssertTrue(r.isStreaming)
        let item = try XCTUnwrap(r.player?.currentItem)
        for _ in 0..<400 where item.status == .unknown { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(item.status, .readyToPlay, "\(String(describing: item.error))")
        XCTAssertNil(r.problem)
        // Each part comes once. A second read needs no network.
        let calls = await log.value
        XCTAssertEqual(calls.count, Set(calls).count)
        _ = try await cache.read(offset: 0, length: 100)
        let after = await log.value
        XCTAssertEqual(after.count, calls.count)
    }

    func testOfflineSaysWhatWorks() async throws {
        let cache = RangeCache(name: "t", size: 5_000_000, folder: tempFolder()) { _ in throw URLError(.notConnectedToInternet) }
        let state = makeState(storage: FakeStorage(cache: cache))
        await state.library.refresh()
        await state.open(try offloadNewest(state))
        let r = try XCTUnwrap(state.review)
        for _ in 0..<400 where r.problem == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(r.problem?.contains("offline"), true, r.problem ?? "no message")
        try snap(state, "session-offline")
    }

    func testUndoPutsASessionBack() async throws {
        let state = await libraryState()
        let entry = try XCTUnwrap(state.library.visible.last?.entry)
        state.moveToTrash([entry])
        for _ in 0..<400 where state.toast == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: entry.folder.path))
        let undo = try XCTUnwrap(state.toast?.undo)
        XCTAssertEqual(undo.count, 1)
        try snap(state, "library-toast")
        state.putBack(undo)
        for _ in 0..<400 where !FileManager.default.fileExists(atPath: entry.folder.path) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: entry.folder.path))
    }

    // MARK: Colors

    /// Every text color reaches 4.5:1 on every surface it sits on, in both looks.
    func testTextContrast() throws {
        let texts: [(String, Color)] = [("text", Palette.text), ("secondary", Palette.textSecondary), ("tertiary", Palette.textTertiary),
                                        ("coral", Palette.coralText), ("me", Palette.me), ("others", Palette.others)]
        let grounds: [(String, Color)] = [("ground", Palette.ground), ("sidebar", Palette.sidebar), ("surface", Palette.surface), ("raised", Palette.raised)]
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: look))
            for (tn, t) in texts {
                for (gn, g) in grounds where !(gn == "raised" && ["me", "others"].contains(tn)) {
                    let ratio = Self.contrast(t, g, appearance)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(tn) on \(gn) in \(look.rawValue): \(ratio)")
                }
            }
            XCTAssertGreaterThanOrEqual(Self.contrast(BrandTokens.onCoral, BrandTokens.coral, appearance), 4.5)
        }
    }

    private static func contrast(_ a: Color, _ b: Color, _ appearance: NSAppearance) -> Double {
        func luminance(_ c: Color) -> Double {
            var out = 0.0
            appearance.performAsCurrentDrawingAppearance {
                let n = NSColor(c).usingColorSpace(.sRGB)!
                let f = { (x: CGFloat) -> Double in x <= 0.04045 ? Double(x) / 12.92 : pow((Double(x) + 0.055) / 1.055, 2.4) }
                out = 0.2126 * f(n.redComponent) + 0.7152 * f(n.greenComponent) + 0.0722 * f(n.blueComponent)
            }
            return out
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    // MARK: Interaction budgets

    /// Every interaction of the window, from the change to the drawn frame, stays under 200 ms.
    static let interactionBudgetMs = 200.0

    /// A window over a library of 200 sessions, drawn once.
    private func bigLibrary(size: CGSize = CGSize(width: 1320, height: 820)) async throws
        -> (SessionsState, NSHostingView<SessionsRootView>, NSWindow) {
        let big = tempFolder()
        try SessionsDemo.writeMany(into: big, count: 200)
        let state = await libraryState(big)
        XCTAssertEqual(state.library.visible.count, 200)
        // The app does this after launch.
        await SessionsWindow.warmUp(state, pause: .zero)
        let host = Self.host(SessionsRootView(state: state), size: size)
        return (state, host, try XCTUnwrap(host.window))
    }

    /// Lets the window go idle, as between two actions of a person, then runs the
    /// change, lays out and draws, and checks the time against the budget.
    @discardableResult
    private func measure(_ name: String, _ host: NSView, _ change: () async throws -> Void) async rethrows -> Double {
        try? await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        host.display()
        let start = Date()
        try await change()
        host.layoutSubtreeIfNeeded()
        host.display()
        let ms = Date().timeIntervalSince(start) * 1000
        print(String(format: "Interaction %@: %.1f ms", name, ms))
        XCTAssertLessThan(ms, Self.interactionBudgetMs, "\(name) took \(Int(ms)) ms")
        return ms
    }

    func testPagesStayBuiltAndOnlyTheOneThatShowsWorks() async throws {
        let state = await libraryState()
        let host = Self.host(SessionsRootView(state: state))
        XCTAssertEqual(state.pages.pages, [.library])
        await SessionsWindow.warmUp(state, pause: .zero) { host.layoutSubtreeIfNeeded() }
        XCTAssertEqual(Set(state.pages.pages), Set(SessionsState.Page.all))
        XCTAssertEqual(state.page, .library, "building a page does not show it")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(state.storage.report, "a hidden page reads nothing")
        let shown = { SessionsState.Page.all.filter { state.pages.place(of: $0)?.isShown == true } }
        XCTAssertEqual(shown(), [.library])

        state.show(.storage)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(shown(), [.storage])
        XCTAssertNotNil(state.storage.report, "the page that shows does its work")
        XCTAssertEqual(state.pages.pages.count, SessionsState.Page.all.count, "no page is built twice")

        // The room for the window buttons follows the sidebar on the page that shows.
        state.showSidebar = false
        XCTAssertEqual(state.pages.place(of: .storage)?.isBesideRail, true)
        XCTAssertEqual(state.pages.place(of: .library)?.isBesideRail, false)
        state.show(.library)
        XCTAssertEqual(state.pages.place(of: .library)?.isBesideRail, true)
    }

    func testAPageThatWasHiddenDrawsInTheNewLook() async throws {
        let state = await libraryState()
        let host = Self.host(SessionsRootView(state: state))
        let window = try XCTUnwrap(host.window)
        state.show(.storage); host.layoutSubtreeIfNeeded(); host.display()
        window.appearance = NSAppearance(named: .aqua)
        host.layoutSubtreeIfNeeded(); host.display()
        state.show(.library); host.layoutSubtreeIfNeeded(); host.display()
        try await Task.sleep(for: .milliseconds(200))
        let after = try Self.png(host)
        let fresh = try Self.png(Self.host(SessionsRootView(state: state), appearance: .aqua))
        XCTAssertLessThan(try Self.difference(after, fresh), 0.01, "the library kept the dark look")
        try keep(after, "library-after-a-change-of-look.png")
    }

    /// The player view stays from one session to the next: the picture must be the one of the new session.
    func testTheNextSessionStartsFresh() async throws {
        let state = await openState()
        let host = Self.host(SessionsRootView(state: state))
        let first = try XCTUnwrap(state.review)
        first.tab = .transcript
        host.layoutSubtreeIfNeeded()
        let other = try XCTUnwrap(state.library.library.entries.first { $0.hasRecording && $0.id != first.entry.id })
        await state.open(other)
        host.layoutSubtreeIfNeeded(); host.display()
        try await Task.sleep(for: .milliseconds(500))
        let stepped = try Self.png(host)
        let fresh = try await { () async throws -> Data in
            let h = Self.host(SessionsRootView(state: state)); try await Task.sleep(for: .milliseconds(500)); return try Self.png(h)
        }()
        XCTAssertLessThan(try Self.difference(stepped, fresh), 0.01, "something of the session before stayed")
        try keep(stepped, "session-next.png")
        // Open and close many times: each view stops its watch before it goes.
        for _ in 0..<3 { await state.open(first.entry); host.layoutSubtreeIfNeeded(); state.closeSession(); host.layoutSubtreeIfNeeded() }
    }

    /// In a small window the recording was 15 pt high: the title, the controls and the speaker rows took the rest.
    func testTheRecordingStaysLargeInASmallWindow() async throws {
        let state = await openState()
        XCTAssertNotNil(state.review?.player)
        func player(_ view: NSView) -> NSView? { view is AVPlayerView ? view : view.subviews.lazy.compactMap(player).first }
        for (name, size, least) in [("smallest", CGSize(width: 820, height: 560), CGFloat(130)),
                                    ("narrow", CGSize(width: 840, height: 820), 250),
                                    ("low", CGSize(width: 1320, height: 560), 300),
                                    ("large", CGSize(width: 1320, height: 820), 400)] {
            let host = Self.host(SessionsRootView(state: state), size: size)
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
            let height = try XCTUnwrap(player(host), name).frame.height
            print("Recording height \(name) \(Int(size.width)) x \(Int(size.height)): \(Int(height)) pt")
            XCTAssertGreaterThanOrEqual(height, least, "\(name): \(size)")
            try snap(state, "recording-\(name)", size: size)
        }
    }

    func testAnotherListOpensAtItsTop() async throws {
        let (state, _, _) = try await bigLibrary()
        let library = state.library
        library.selection = library.visible[40].entry.id
        let before = library.listNumber
        library.organizer.scope = .person("Dana Ruiz")
        XCTAssertEqual(library.selection, library.rowIds.first)
        XCTAssertEqual(library.listNumber, before + 1)
        library.move(by: 1)
        XCTAssertEqual(library.selection, library.rowIds[1])
        XCTAssertEqual(library.listNumber, before + 1, "the arrow keys stay in the list")
    }

    // The interactions on a library of 200 sessions, in four tests that run side by side.

    func testOpeningAndReadingOnALargeLibraryStayUnderBudget() async throws {
        let (state, host, _) = try await bigLibrary()
        let library = state.library

        let one = try XCTUnwrap(library.visible.dropFirst(3).first?.entry.id), other = try XCTUnwrap(library.visible.dropFirst(40).first?.entry.id)
        await measure("open a session", host) { await state.open(id: one) }
        XCTAssertEqual(state.review?.entry.id, one)
        await measure("next session", host) { await state.open(id: other) }
        for tab in [ReviewTab.transcript, .moments, .summary] { await measure("tab \(tab.rawValue)", host) { state.review?.tab = tab } }
        await measure("hide the side panel", host) { state.showTranscript = false }
        await measure("show the side panel", host) { state.showTranscript = true }
        await measure("back to the library", host) { state.closeSession() }
        await measure("arrow down", host) { library.move(by: 1) }
    }

    func testOrganizingALargeLibraryStaysUnderBudget() async throws {
        let (state, host, window) = try await bigLibrary()
        let library = state.library
        await measure("scope person", host) { library.organizer.scope = .person("Dana Ruiz") }
        XCTAssertTrue(library.visible.allSatisfy { $0.entry.people.contains { $0.label == "Dana Ruiz" } })
        await measure("scope moments", host) { library.organizer.scope = .moments }
        await measure("scope all", host) { library.organizer.scope = .all }
        await measure("meetings only", host) { library.meetingsOnly = true }
        await measure("everything", host) { library.meetingsOnly = false }
        for sort in LibraryOrganizer.Sort.allCases.reversed() { await measure("sort \(sort.rawValue)", host) { library.organizer.sort = sort } }
        await measure("hide short clips", host) { library.hideShorterThanMs = 20 * 60_000; library.hideShorterThanMs = 0 }
        await measure("fold the sidebar", host) { state.showSidebar = false }
        await measure("unfold the sidebar", host) { state.showSidebar = true }
        await measure("light appearance", host) { window.appearance = NSAppearance(named: .aqua) }
        await measure("dark appearance", host) { window.appearance = NSAppearance(named: .darkAqua) }
    }

    func testSearchingALargeLibraryStaysUnderBudget() async throws {
        let (state, host, _) = try await bigLibrary()
        let library = state.library
        // The search panel: open, each key, the arrows, close.
        await measure("open search", host) { state.openSearch() }
        for n in 1..."migration".count {
            await measure("search key \(n)", host) {
                state.search.text = String("migration".prefix(n))
                await state.search.pending?.value
            }
        }
        XCTAssertTrue(state.search.groups.contains { $0.title == "Said" })
        await measure("search arrow", host) { state.search.move(1) }
        await measure("close search", host) { state.closeSearch() }

        await measure("filter the list", host) {
            library.query = "migration slipped"
            await library.pendingSearch?.value
        }
        XCTAssertEqual(library.hits.count, 1)
        await measure("clear the filter", host) {
            library.query = ""
            await library.pendingSearch?.value
        }
        XCTAssertEqual(library.hits.count, 200)
    }

    func testThePagesOfALargeLibraryStayUnderBudget() async throws {
        let (state, host, _) = try await bigLibrary()
        for pane in SettingsWindow.Pane.allCases { await measure("settings \(pane.title)", host) { state.show(.settings(pane)) } }
        await measure("settings to library", host) { state.show(.library) }
        await measure("calendar", host) { state.show(.calendar) }
        await measure("storage", host) { state.show(.storage) }
        await measure("library", host) { state.show(.library) }
        await measure("open the guide", host) { state.guide = Guide() }
        await measure("next guide card", host) { state.guide?.next() }
        await measure("close the guide", host) { state.guide = nil }
    }

    // MARK: Resize, zoom and full screen
    // A drag of the window corner, step by step, and the jump to a zoomed and a full-screen size,
    // on each page with each page already built, as in the app. In four tests that run side by side.

    /// A large library with every page built, in a window that can be resized.
    private func resizableLibrary() async throws -> (SessionsState, NSHostingView<SessionsRootView>, NSWindow) {
        let (state, host, window) = try await bigLibrary()
        for page in SessionsState.Page.all { state.pages.keep(page) }
        host.layoutSubtreeIfNeeded()
        return (state, host, window)
    }

    /// A list or a page that shows touches the right edge.
    private func reaches(_ view: NSView, _ w: CGFloat, in host: NSView) -> Bool {
        if view is NSScrollView, !view.isHiddenOrHasHiddenAncestor, abs(view.convert(view.bounds, to: host).maxX - w) < 1 { return true }
        return view.subviews.contains { reaches($0, w, in: host) }
    }

    private func size(_ w: CGFloat, _ h: CGFloat, _ host: NSView, _ window: NSWindow) async throws -> Double {
        // The window takes other work between two steps, as in a drag. Without this pause
        // SwiftUI keeps the old layout, and the clock measures nothing.
        try await Task.sleep(for: .milliseconds(8))
        let start = ContinuousClock.now
        window.setContentSize(NSSize(width: w, height: h))
        host.layoutSubtreeIfNeeded()
        host.display()
        let ms = (ContinuousClock.now - start) / .milliseconds(1)
        XCTAssertTrue(reaches(host, w, in: host), "the content did not take the width \(w)")
        XCTAssertEqual(host.bounds.size, NSSize(width: w, height: h))
        return ms
    }

    private func drag(_ name: String, _ host: NSView, _ window: NSWindow) async throws {
        // From a wide window to the smallest one, over the width where the panel moves below the player.
        var steps: [Double] = []
        for w in stride(from: CGFloat(1600), through: 820, by: -40) { steps.append(try await size(w, 560 + w / 4, host, window)) }
        steps.removeFirst()
        let middle = steps.sorted()[steps.count / 2], worst = steps.max() ?? 0
        print("Interaction resize \(name), middle step: \(String(format: "%.1f", middle)) ms")
        print("Interaction resize \(name), slowest step: \(String(format: "%.1f", worst)) ms")
        XCTAssertLessThan(worst, 200, "a step of the resize of \(name)")
        for (jump, w, h) in [("zoom", CGFloat(1728), CGFloat(1079)), ("full screen", 3008, 1692), ("back", 1320, 820)] {
            let ms = try await size(w, h, host, window)
            print("Interaction \(jump) \(name): \(String(format: "%.1f", ms)) ms")
            XCTAssertLessThan(ms, 200, "\(jump) of \(name)")
        }
    }

    private func dragPages(_ pages: [(String, SessionsState.Page)]) async throws {
        let (state, host, window) = try await resizableLibrary()
        for (name, page) in pages {
            state.show(page)
            host.layoutSubtreeIfNeeded()
            try await drag(name, host, window)
        }
    }

    func testResizingTheLibraryAndTheCalendarStaysSmooth() async throws {
        try await dragPages([("library", .library), ("calendar", .calendar)])
    }

    func testResizingStorageAndSettingsStaysSmooth() async throws {
        try await dragPages([("storage", .storage), ("settings", .settings(.recording))])
    }

    func testResizingASessionStaysSmooth() async throws {
        let (state, host, window) = try await resizableLibrary()
        let one = try XCTUnwrap(state.library.visible.dropFirst(3).first?.entry.id)
        await state.open(id: one)
        host.layoutSubtreeIfNeeded()
        try await drag("session", host, window)
    }

    func testEachSizeDrawsTheWholeWindow() async throws {
        let (state, host, window) = try await resizableLibrary()
        let one = try XCTUnwrap(state.library.visible.dropFirst(3).first?.entry.id)
        await state.open(id: one)
        for (w, h) in [(CGFloat(820), CGFloat(560)), (3008, 1692)] {
            for (name, page) in [("session", SessionsState.Page?.none), ("library", .library), ("calendar", .calendar), ("storage", .storage),
                                 ("dictionary", .dictionary), ("settings", .settings(.recording))] {
                if let page { state.closeSession(); state.show(page) }
                try await Task.sleep(for: .milliseconds(100))
                _ = try await size(w - 1, h, host, window)
                _ = try await size(w, h, host, window)
                let png = try Self.png(host)
                XCTAssertLessThan(try Self.holes(png), 0.02, "\(name) at \(w) x \(h)")
                try keep(png, "size-\(Int(w))-\(name).png")
            }
            await state.open(id: one)
        }
    }

    // MARK: The screen when the clock stops
    // The times above are only true when the screen has changed at the moment the clock stops:
    // no fade that has just begun, no layout that is still to come. In three tests that run side by side.

    private func clockLibrary() async throws -> (SessionsState, NSHostingView<SessionsRootView>, NSWindow) {
        let (state, host, window) = try await bigLibrary()
        for page in SessionsState.Page.all { state.pages.keep(page) }
        await DemoCenter.warmScreens()
        return (state, host, window)
    }

    private func check(_ name: String, _ host: NSView, rightOf x: Double = 0, _ change: () async throws -> Void) async throws {
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        host.display()
        try await change()
        host.layoutSubtreeIfNeeded()
        host.display()
        let stop = try Self.png(host)
        try await Task.sleep(for: .milliseconds(500))
        host.layoutSubtreeIfNeeded()
        host.display()
        let rest = try Self.png(host)
        let other = try Self.difference(stop, rest, rightOf: x)
        print(String(format: "Picture %@: %.1f %% changes after the clock stops", name, other * 100))
        XCTAssertLessThan(other, 0.01, "\(name): the screen was not there yet")
        try keep(stop, "clock-\(name).png")
        try keep(rest, "rest-\(name).png")
    }

    func testThePagesHaveChangedWhenTheClockStops() async throws {
        let (state, host, _) = try await clockLibrary()
        try await check("calendar", host) { state.show(.calendar) }
        try await check("settings", host) { state.show(.settings(.recording)) }
        try await check("library", host) { state.show(.library) }
    }

    func testTheSessionsHaveChangedWhenTheClockStops() async throws {
        let (state, host, _) = try await clockLibrary()
        let ids = state.library.visible.prefix(6).map(\.entry.id)
        // The stage does not count: the player learns later that the made-up recording does not play.
        try await check("open a session", host, rightOf: 0.72) { await state.open(id: ids[3]) }
        try await check("next session", host, rightOf: 0.72) { await state.open(id: ids[4]) }
        try await check("back to the library", host) { state.closeSession() }
        // The stage does not count here too: the sharp picture takes the place of the small one.
        try await check("add the demo", host, rightOf: 0.72) {
            state.startDemo()
            for _ in 0..<500 where state.review?.entry.isDemo != true { try await Task.sleep(for: .milliseconds(2)) }
            XCTAssertEqual(state.review?.entry.isDemo, true)
        }
        try await check("close the demo", host) { state.closeSession() }
    }

    func testTheWindowHasChangedWhenTheClockStops() async throws {
        let (_, host, window) = try await clockLibrary()
        try await check("light", host) { window.appearance = NSAppearance(named: .aqua) }
        try await check("zoom", host) { window.setContentSize(NSSize(width: 1728, height: 1079)) }
        try await check("full screen", host) { window.setContentSize(NSSize(width: 3008, height: 1692)) }
        try await check("smallest", host) { window.setContentSize(NSSize(width: 820, height: 560)) }
    }

    func testOpeningTheShortClipsIsFast() async throws {
        let (state, host, _) = try await bigLibrary()
        state.library.hideShorterThanMs = 30 * 60_000
        XCTAssertTrue(state.library.short.isEmpty, "a meeting is never a short clip")
        let state2 = await libraryState()
        let host2 = Self.host(SessionsRootView(state: state2))
        state2.library.hideShorterThanMs = 60_000
        await measure("open short clips", host2) { state2.library.showShort = true }
        _ = host
    }

    // MARK: Helpers

    /// Offscreen windows live until the test ends.
    private static var keptWindows: [NSWindow] = []

    static func host<V: View>(_ view: V, size: CGSize = CGSize(width: 1320, height: 820),
                              appearance: NSAppearance.Name = .darkAqua) -> NSHostingView<V> {
        // The real window style and the real content view.
        let host = SessionsWindow.makeContent(view)
        let window = SessionsWindow.makeWindow(size: size)
        window.appearance = NSAppearance(named: appearance)
        keptWindows.append(window)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        host.display()
        return host
    }

    static func png(_ host: NSView) throws -> Data {
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    static func key(_ code: UInt16, _ chars: String, _ mods: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0,
                         context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
                         keyCode: code)!
    }

    /// Draws the window in both looks, and checks that no part stays blank.
    private func snap(_ state: SessionsState, _ name: String, size: CGSize = CGSize(width: 1320, height: 820)) throws {
        for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let png = try Self.png(Self.host(SessionsRootView(state: state), size: size, appearance: appearance))
            let holes = try Self.holes(png)
            XCTAssertLessThan(holes, 0.02, "\(name)-\(look): \(Int(holes * 100)) % of the window drew nothing")
            try keep(png, "\(name)-\(look).png")
        }
    }

    /// The part of two pictures of the same size that is not the same.
    /// With `rightOf`, only the part of the width after it counts.
    static func difference(_ a: Data, _ b: Data, rightOf start: Double = 0) throws -> Double {
        let x = try XCTUnwrap(NSBitmapImageRep(data: a)), y = try XCTUnwrap(NSBitmapImageRep(data: b))
        guard x.pixelsWide == y.pixelsWide, x.pixelsHigh == y.pixelsHigh else { return 1 }
        var other = 0, total = 0
        for i in stride(from: 4 + Int(Double(x.pixelsWide) * start), to: x.pixelsWide, by: 16) {
            for j in stride(from: 4, to: x.pixelsHigh, by: 16) {
                total += 1
                guard let p = x.colorAt(x: i, y: j), let q = y.colorAt(x: i, y: j) else { continue }
                if abs(p.redComponent - q.redComponent) + abs(p.greenComponent - q.greenComponent) + abs(p.blueComponent - q.blueComponent) > 0.1 { other += 1 }
            }
        }
        return Double(other) / Double(max(total, 1))
    }

    /// Rows of pixels where something is drawn 4 pt from the right edge of the window. A page that
    /// fits keeps its margin there: only a hairline goes to the edge.
    static func cutAtTheRight(_ png: Data) throws -> Int {
        let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
        let x = rep.pixelsWide - 8
        let ground = try XCTUnwrap(rep.colorAt(x: x, y: 8))
        return (0..<rep.pixelsHigh).filter { y in
            guard let c = rep.colorAt(x: x, y: y) else { return false }
            return abs(c.redComponent - ground.redComponent) + abs(c.greenComponent - ground.greenComponent)
                + abs(c.blueComponent - ground.blueComponent) > 0.06
        }.count
    }

    /// The part of a picture with no pixel: a view that did not draw.
    static func holes(_ png: Data) throws -> Double {
        let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
        var clear = 0, total = 0
        for x in stride(from: 4, to: rep.pixelsWide, by: 40) {
            for y in stride(from: 4, to: rep.pixelsHigh, by: 40) {
                total += 1
                if (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) < 0.5 { clear += 1 }
            }
        }
        return Double(clear) / Double(max(total, 1))
    }

    private func keep(_ png: Data, _ name: String) throws {
        XCTAssertGreaterThan(png.count, 5_000, name)
        guard let dir = ProcessInfo.processInfo.environment["ANNOTATE_SNAPSHOT_DIR"] else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url)
    }
}

struct FakeCalendarAccess: CalendarAccess {
    var connected = true
    /// A sign-in that macOS guards: `token` fails until the person said yes.
    var lock: SignInLock?
    func token() async throws -> String {
        guard connected else { throw CalendarModel.Problem.notConnected }
        if let lock, await lock.locked { throw CalendarModel.Problem.locked }
        return "token"
    }
    func connect() async throws { await lock?.connected() }
    func allow() async -> Bool { await lock?.ask() ?? false }
}

/// The Google sign-in when it needs the person's OK. No dialog: `answer` is what the person chooses.
actor SignInLock {
    private(set) var locked = true
    private(set) var asked = 0
    private(set) var connects = 0
    private var answer: Bool

    init(answer: Bool = true) { self.answer = answer }

    func set(answer: Bool) { self.answer = answer }
    func connected() { connects += 1 }
    func ask() -> Bool {
        asked += 1
        if answer { locked = false }
        return answer
    }
}

actor CallLog {
    var value: [String] = []
    func add(_ s: String) { value.append(s) }
}

/// A Storage backend with a fixed report.
struct FakeStorage: StorageBackend {
    let calls = CallLog()
    /// With a lock, one more session waits for the person's OK, and the page shows Allow.
    var lock: SignInLock?
    /// Sizes with one more digit, as a real disk has them: the wide form of the page needs more room.
    var longNumbers = false
    /// Plays an offloaded recording when set.
    var cache: RangeCache?

    func stream(session: URL, path: String) -> RangeCache? { cache }

    func report() async throws -> StorageReport {
        // After "Sync now" took the session that was never sent, it is in Drive.
        let sent = await calls.value.contains { $0.hasPrefix("sync ") && $0 != "sync 0" } ? #""sync_state":"done","# : ""
        var waits = ""
        if let lock {
            let state = await lock.locked ? "waiting_for_keychain" : "done"
            waits = """
            {"session_id":"d","folder":"/tmp/d","title":"Design review","started_at":"2026-12-16T18:00:00.000Z","age_days":1,
             "is_old":false,"local_bytes":640000000,"offloaded_bytes":0,"reclaimable_bytes":0,"sync_state":"\(state)",
             "files":[{"path":"recording.mp4","size":640000000,"kind":"recording","location":"local","reclaimable":false}]},
            """
        }
        let json = """
        {"policy":{"keep_days":30,"min_file_bytes":20971520,"auto_offload":true},
         "total_local_bytes":2400000000,"total_offloaded_bytes":800000000,"reclaimable_bytes":1200000000,
         "sessions":[\(waits)
          {"session_id":"a","folder":"/tmp/a","title":"Q4 forecast review","started_at":"2026-12-17T04:00:00.000Z","age_days":0,
           "is_old":false,"local_bytes":1100000000,"offloaded_bytes":0,"reclaimable_bytes":0,"sync_state":"done",
           "files":[{"path":"recording.mp4","size":1050000000,"kind":"recording","location":"local","reclaimable":false},
                    {"path":"moments/1.png","size":50000000,"kind":"screenshot","location":"local","reclaimable":false}]},
          {"session_id":"b","folder":"/tmp/b","title":"Kickoff","started_at":"2026-10-01T16:00:00.000Z","age_days":77,
           "is_old":true,"local_bytes":1250000000,"offloaded_bytes":0,"reclaimable_bytes":1200000000,"sync_state":"done",
           "files":[{"path":"recording.mp4","size":1200000000,"kind":"recording","location":"local","reclaimable":true},
                    {"path":"session.json","size":50000000,"kind":"text","location":"local","reclaimable":false}]},
          {"session_id":"c","folder":"/tmp/c","title":"Old planning","started_at":"2026-09-01T16:00:00.000Z","age_days":107,
           "is_old":true,"local_bytes":50000000,"offloaded_bytes":800000000,"reclaimable_bytes":0,\(sent)
           "files":[{"path":"recording.mp4","size":800000000,"kind":"recording","location":"offloaded","reclaimable":false}]}
         ]}
        """
        let text = !longNumbers ? json : json
            .replacingOccurrences(of: #""total_local_bytes":2400000000"#, with: #""total_local_bytes":2460000000"#)
            .replacingOccurrences(of: #""total_offloaded_bytes":800000000"#, with: #""total_offloaded_bytes":812300000"#)
            .replacingOccurrences(of: #""reclaimable_bytes":1200000000,\n         "sessions""#, with: #""reclaimable_bytes":1230000000,\n         "sessions""#)
        return try AnnotateJSON.decoder().decode(StorageReport.self, from: Data(text.utf8))
    }

    func offload(session: URL, force: Bool) async throws -> OffloadResult {
        await calls.add("offload \(session.lastPathComponent)")
        return try Self.freedB()
    }

    func autoOffload() async -> [OffloadResult] {
        await calls.add("auto")
        return [try! Self.freedB()]
    }

    static func freedB() throws -> OffloadResult {
        try AnnotateJSON.decoder().decode(OffloadResult.self, from: Data(#"{"session_id":"b","freed_bytes":1200000000,"offloaded":[],"skipped":{}}"#.utf8))
    }

    func fetch(session: URL, paths: [String]?, progress: @escaping @Sendable (Double) -> Void) async throws -> [String] {
        progress(1)
        return []
    }

    func streamLink(session: URL, path: String) -> URL? { URL(string: "https://drive.google.com/file/d/x/view") }
    func setPolicy(_ policy: StoragePolicy) async {}
    func syncAll(folders: [URL]) async throws -> SyncRun? {
        await calls.add("sync \(folders.count)")
        guard let lock else { return SyncRun(synced: folders.count) }
        // The session that waited goes too, when Annotate can read the sign-in.
        return await lock.locked ? SyncRun(needOK: folders.count + 1) : SyncRun(synced: folders.count + 1)
    }
    func signIn() async -> GoogleSignInState { await lock?.locked == true ? .needsOK : .ok }
    func allow() async -> Bool {
        await calls.add("allow")
        return await lock?.ask() ?? false
    }
}
