@testable import AnnotateCore
import AppKit
import SwiftUI
import XCTest
@testable import AnnotateApp

/// Facts of the layout that the review pictures of build 433 showed as faults: a session whose tabs
/// had one line of room in the smallest window, cut titles in the calendar, page titles at two
/// heights, a red line that was no fault, and a switch that was coral while it could not change.
@MainActor
final class PageLookTests: XCTestCase {
    private var base: URL!
    private var defaults: UserDefaults!
    private var saved: [(String, String?)] = []
    private var shown: [NSWindow] = []
    private static let variables = ["ANNOTATE_SETTINGS_FILE", "ANNOTATE_SUPPORT_DIR", "ANNOTATE_SESSIONS_ROOT", "ANNOTATE_AGENT_HOME"]
    static let large = CGSize(width: 1320, height: 820), small = CGSize(width: 820, height: 560)

    override func setUp() async throws {
        _ = NSApplication.shared
        base = tempFolder()
        for name in ["sessions", "support", "home"] {
            try FileManager.default.createDirectory(at: base.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        saved = Self.variables.map { ($0, ProcessInfo.processInfo.environment[$0]) }
        setenv("ANNOTATE_SETTINGS_FILE", base.appendingPathComponent("settings.json").path, 1)
        setenv("ANNOTATE_SUPPORT_DIR", base.appendingPathComponent("support").path, 1)
        setenv("ANNOTATE_SESSIONS_ROOT", base.appendingPathComponent("sessions").path, 1)
        setenv("ANNOTATE_AGENT_HOME", base.appendingPathComponent("home").path, 1)
        PosterStore.shared = PosterStore(folder: tempFolder())
        defaults = UserDefaults(suiteName: "annotate.tests.\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        for window in shown { window.orderOut(nil); window.contentView = nil }
        shown = []
        for (name, value) in saved {
            if let value { setenv(name, value, 1) } else { unsetenv(name) }
        }
        if let base { try? FileManager.default.removeItem(at: base) }
    }

    private func makeState() -> SessionsState {
        let library = LibraryModel(library: SessionLibrary(root: base.appendingPathComponent("sessions"), syncQueueURL: nil), defaults: defaults)
        return SessionsState(library: library, settings: SettingsStore(url: base.appendingPathComponent("settings.json")),
                             calendarAccess: nil, storageBackend: FakeStorage(), background: false, dictionaryStore: nil)
    }

    /// The demo library: made-up sessions in the folder of this test.
    private func demoState() async throws -> SessionsState {
        try await SessionsDemo.write(into: base.appendingPathComponent("sessions"))
        let state = makeState()
        await state.library.refresh()
        return state
    }

    /// A view in a window as the app makes it, not on the screen, with the places of its named parts.
    private func places<V: View>(of view: V, size: CGSize, settle: Int = 200) async throws -> [String: CGRect] {
        let box = SettingsMenuTests.PlacesBox()
        let host = SessionsWindowTests.host(SettingsMenuTests.tracked(view, into: box), size: size, appearance: .aqua)
        if let window = host.window { shown.append(window) }
        try await Task.sleep(for: .milliseconds(settle))
        host.layoutSubtreeIfNeeded()
        host.display()
        try await Task.sleep(for: .milliseconds(50))
        return box.frames
    }

    // MARK: A session in the smallest window

    func testTheTabsOfASessionHaveRoomInTheSmallestWindow() async throws {
        // The cause, in numbers. Below the recording the panel of the smallest window has 173 points:
        // the tab row, the search field and one line.
        let content = CGSize(width: Self.small.width, height: Self.small.height - SessionsMetrics.header)
        XCTAssertLessThan(ReviewView.panelHeightBelow(content.height, guide: false), ReviewView.panelMinHeight)
        XCTAssertTrue(ReviewView.beside(content, guide: false, panel: true), "a low window has the panel beside the recording")
        // A narrow window that is high keeps the panel below, where it has the room.
        XCTAssertFalse(ReviewView.beside(CGSize(width: 820, height: 900), guide: false, panel: true))
        // Too narrow for both: the recording keeps a width that shows it.
        XCTAssertFalse(ReviewView.beside(CGSize(width: 700, height: 508), guide: false, panel: true))
        // A wide window as before, and with no panel there is nothing to place.
        XCTAssertTrue(ReviewView.beside(CGSize(width: 1320, height: 768), guide: false, panel: true))
        XCTAssertFalse(ReviewView.beside(content, guide: false, panel: false))

        let state = try await demoState()
        await state.open(state.library.visible.first?.entry)
        let review = try XCTUnwrap(state.review)
        review.tab = .transcript
        let small = try await places(of: SessionsRootView(state: state), size: Self.small)
        let panel = try XCTUnwrap(small["session panel"])
        XCTAssertGreaterThan(panel.height, 400, "the tabs have the height of the window below the header")
        XCTAssertEqual(panel.maxX, Self.small.width, accuracy: 1, "the panel stands at the right")
        XCTAssertGreaterThanOrEqual(panel.minX, ReviewView.stageMinWidth, "the recording keeps its width")

        // The line under the title says less in the narrow recording, and cuts no word: "Thursday, D…" was there.
        let entry = review.entry
        XCTAssertFalse(entry.people.isEmpty, "the demo meeting has people")
        XCTAssertLessThan(SessionFacts.date(entry.startedAt, .short).count, SessionFacts.date(entry.startedAt, .long).count)
        func facts(_ width: CGFloat) async throws -> [String: CGRect] {
            let view = SessionFacts(entry: entry, durationMs: 1_920_000).frame(width: width, alignment: .leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            return try await places(of: view, size: CGSize(width: 1200, height: 100), settle: 80).filter { $0.key.hasPrefix("session facts") }
        }
        let wide = try await facts(900), narrow = try await facts(panel.minX - 48)
        XCTAssertEqual(Array(wide.keys), ["session facts: long"])
        let form = try XCTUnwrap(narrow.first)
        XCTAssertNotEqual(form.key, "session facts: long", "the long date does not fit beside the panel")
        XCTAssertLessThanOrEqual(form.value.width, panel.minX - 48 + 0.5, "the line that shows fits whole")
    }

    // MARK: Calendar

    private func item(_ title: String, recorded: Bool = true) throws -> CalendarItem {
        let start = try XCTUnwrap(UTCStamp("2026-12-17T16:00:00.000Z"))
        return CalendarItem(id: "event:\(title)", title: title, start: start, end: start.advanced(byMilliseconds: 45 * 60_000), eventId: "e",
                            joinURL: nil, meetingCode: nil, people: [], sessionIds: recorded ? ["s"] : [], declined: false)
    }

    func testAnEventTitleWrapsInANarrowDay() async throws {
        XCTAssertEqual(EventBlock.rows(height: 22), .title)
        XCTAssertEqual(EventBlock.rows(height: 39), .twoLines)
        XCTAssertEqual(EventBlock.rows(height: 52), .twoLinesAndTime)

        let state = makeState()
        // A day of the week in the smallest window is about 71 points wide. A meeting of 45 minutes is 39 high.
        func block(_ title: String, width: CGFloat = 71, height: CGFloat = 39) async throws -> [String: CGRect] {
            let view = EventBlock(item: try item(title), state: state, height: height).frame(width: width, height: height)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            return try await places(of: view, size: CGSize(width: 400, height: 200), settle: 80)
        }
        let long = try await block("Q4 forecast review")
        let short = try await block("1:1")
        let oneLine = try XCTUnwrap(short["event title"]).height
        XCTAssertGreaterThan(try XCTUnwrap(long["event title"]).height, oneLine * 1.8, "a long title takes two lines")
        XCTAssertNil(long["event time"], "and the line of the time: the place in the grid says when it is")
        XCTAssertLessThanOrEqual(try XCTUnwrap(long["event title"]).maxY, 39, "the two lines are inside the block")

        XCTAssertNotNil(short["event time"], "a title that fits in one line keeps the time below it")

        // A wide day: the title in one line, and the time.
        let wide = try await block("Q4 forecast review", width: 180)
        XCTAssertEqual(try XCTUnwrap(wide["event title"]).height, oneLine, accuracy: 0.5)
        XCTAssertNotNil(wide["event time"])

        // A long meeting has room for both.
        let tall = try await block("Q4 forecast review", height: 60)
        XCTAssertGreaterThan(try XCTUnwrap(tall["event title"]).height, oneLine * 1.8)
        XCTAssertNotNil(tall["event time"])
    }

    // MARK: Page titles

    func testEveryPageHasItsTitleAtOneHeight() async throws {
        let state = try await demoState()
        for size in [Self.large, Self.small] {
            var middles: [String: CGFloat] = [:]
            func title(_ name: String) async throws {
                let found = try await places(of: SessionsRootView(state: state), size: size)
                let frame = try XCTUnwrap(found["page title: \(name)"], "\(name) at \(Int(size.width)): \(found.keys.sorted())")
                middles[name] = frame.midY
            }
            state.show(scope: .all)
            try await title(LibraryOrganizer.Scope.all.title)
            state.show(.storage)
            try await title("Storage")
            state.show(.dictionary)
            try await title("Dictionary")
            for pane in [SettingsWindow.Pane.general, .sync, .agents] {
                state.show(.settings(pane))
                try await title(pane.title)
            }
            let first = try XCTUnwrap(middles[LibraryOrganizer.Scope.all.title])
            XCTAssertEqual(first, SessionsMetrics.header / 2, accuracy: 3, "the title is in the top row")
            for (name, middle) in middles {
                XCTAssertEqual(middle, first, accuracy: 0.6, "\(name) at \(Int(size.width)) points wide")
            }
        }
    }

    // MARK: Sidebar

    func testALinePartsTheScrolledSidebarFromItsFilter() async throws {
        let state = try await demoState()
        state.show(scope: .all)
        let top = try await places(of: SessionsRootView(state: state), size: Self.small)
        XCTAssertNotNil(top["sidebar line: off"], "no line while the list is at its top: \(top.keys.sorted())")
        XCTAssertNil(top["sidebar line: on"])

        // The last settings page: the list scrolls to its row.
        state.show(.settings(try XCTUnwrap(SettingsWindow.Pane.allCases.last)))
        let scrolled = try await places(of: SessionsRootView(state: state), size: Self.small, settle: 400)
        XCTAssertNotNil(scrolled["sidebar line: on"], "the line shows while a row is under the filter: \(scrolled.keys.sorted())")
    }

    // MARK: Agents

    func testTheReadOnlySwitchStandsInTheLineOfTheButtons() async throws {
        let state = makeState()
        let page = AgentsPane(store: state.settings, state: state).frame(width: 640).padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        let found = try await places(of: page, size: CGSize(width: 704, height: 900))
        let button = try XCTUnwrap(found["agent button"], "\(found.keys.sorted())")
        let toggle = try XCTUnwrap(found["switch"], "\(found.keys.sorted())")
        XCTAssertEqual(toggle.maxX, button.maxX, accuracy: 0.6, "the switch ends where the buttons of the rows end")
        XCTAssertEqual(640 + 32 - toggle.maxX, AgentRow.padding, accuracy: 0.6, "it is in a card like the rows, with their inset")
        XCTAssertGreaterThan(toggle.minY, button.maxY, "below the agents")
    }

    // MARK: Colours that say something

    func testASwitchThatCannotChangeIsNotCoral() {
        typealias Switch = CardToggleStyle.Switch
        XCTAssertEqual(Switch.track(isOn: true, enabled: true), .on)
        XCTAssertEqual(Switch.track(isOn: true, enabled: false), .onDisabled, "on and disabled: grey, at its place")
        XCTAssertEqual(Switch.track(isOn: false, enabled: false), .off)
        XCTAssertEqual(Switch.track(isOn: false, enabled: true), .off)
    }

    func testTheNoteOfAStepIsCoralOnlyForAFault() {
        // Steps 7 and 9 of onboarding had their plain helper line in coral.
        let model = OnboardingModel(flow: OnboardingFlow(start: .context))
        let layout = StepLayout(title: "T", text: "X", note: ContextCopy.ask, model: model) { EmptyView() } buttons: { EmptyView() }
        XCTAssertEqual(layout.noteTone, .plain, "a note is plain text unless the step says that it is a fault")

        XCTAssertEqual(SearchableCopy.tone(nil, found: true), .plain, "\"On now, with the model of this Mac\" is no fault")
        XCTAssertEqual(SearchableCopy.tone(.claudeCode, found: true), .plain)
        XCTAssertEqual(SearchableCopy.tone(.claudeCode, found: false), .fault, "the agent is not on this Mac")

        XCTAssertEqual(SystemAudioCopy.note(.listening)?.tone, .quiet)
        XCTAssertEqual(SystemAudioCopy.note(.heard)?.tone, .plain, "\"Access works.\" is good news")

        XCTAssertEqual(SpeechCopy.tone(.absent), .plain)
        XCTAssertEqual(SpeechCopy.tone(.ready), .plain)
        XCTAssertEqual(SpeechCopy.tone(.failed("No network")), .fault)
    }

    // MARK: Onboarding, the last step

    func testTheLastStepFillsItsPictureWithTheFourSteps() async throws {
        for step in AgentGuide.Step.allCases {
            XCTAssertFalse(AgentDemoStep.title(step).isEmpty)
            XCTAssertFalse(AgentDemoStep.detail(step).isEmpty)
        }
        let state = try await demoState()
        state.inkTourMoves = false
        for size in [Self.large, Self.small] {
            var flow = OnboardingFlow(start: .agent)
            flow.hasDrawn = true
            state.onboarding = OnboardingModel(flow: flow)
            let found = try await places(of: SessionsRootView(state: state), size: size, settle: 300)
            let tiles = try (1...4).map { try XCTUnwrap(found["agent tile \($0)"], "tile \($0) at \(Int(size.width)): \(found.keys.sorted())") }
            XCTAssertEqual(Set(tiles.map { $0.height.rounded() }).count, 1, "the four tiles have one height")
            XCTAssertEqual(Set(tiles.map { $0.minY.rounded() }).count, 1, "and stand in one row")
            XCTAssertEqual(Set(tiles.map { $0.width.rounded() }).count, 1, "with one width")
            let row = tiles.reduce(tiles[0]) { $0.union($1) }
            XCTAssertGreaterThan(row.width, size.width * 0.5, "the row takes the width of the picture")
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(row), "and is inside the window")
            for (a, b) in zip(tiles, tiles.dropFirst()) { XCTAssertLessThan(a.maxX, b.minX, "the tiles do not overlap") }
        }
        state.onboarding = nil
    }
}
