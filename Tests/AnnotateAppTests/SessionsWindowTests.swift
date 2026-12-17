import AnnotateCore
import AppKit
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

    override func setUp() async throws {
        root = tempFolder()
        // Keep the real settings file untouched. Smart search stays off.
        setenv("ANNOTATE_SETTINGS_FILE", root.appendingPathComponent("settings.json").path, 1)
        try SessionsDemo.write(into: root)
        defaults = UserDefaults(suiteName: "annotate.tests.\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func openState() async -> SessionsState {
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil), defaults: defaults)
        let state = SessionsState(library: library, calendarAccess: nil, storageBackend: FakeStorage())
        await library.refresh()
        await state.open(library.selectedEntry)
        return state
    }

    func testOpensTheLibraryAndTheNewestSessionWithinBudget() async throws {
        // The app builds the window once, after launch (SessionsWindow.prewarm), and
        // reuses it. An open then reads the folder, opens the newest session and draws.
        let warm = Date()
        _ = Self.host(SessionsRootView(state: await openState()))
        print("Sessions window cold build: \(Int(Date().timeIntervalSince(warm) * 1000)) ms")
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil), defaults: defaults)
        let state = SessionsState(library: library, calendarAccess: nil, storageBackend: FakeStorage())
        let host = Self.host(SessionsRootView(state: state))
        let start = Date()
        await library.refresh()
        await state.open(library.selectedEntry)
        host.layoutSubtreeIfNeeded()
        host.display()
        let ms = Date().timeIntervalSince(start) * 1000
        print("Sessions window open: \(Int(ms)) ms")
        XCTAssertLessThan(ms, 300, "library and first review took \(Int(ms)) ms")

        XCTAssertEqual(state.library.hits.count, 3)
        let review = try XCTUnwrap(state.review)
        XCTAssertEqual(review.entry.displayTitle, "Q4 forecast review")
        XCTAssertEqual(review.entry.people.count, 3)
        XCTAssertEqual(review.review.markers.count, 4)
        try keep(Self.png(host), "sessions-window-dark.png")
        try keep(Self.png(Self.host(SessionsRootView(state: state), appearance: .aqua)), "sessions-window-light.png")
    }

    func testNarrowWindowPutsTheTranscriptInATab() async throws {
        let state = await openState()
        let size = CGSize(width: 1040, height: 720)
        try keep(Self.png(Self.host(SessionsRootView(state: state), size: size, appearance: .aqua)), "sessions-narrow-light.png")
        state.showSidebar = false
        try keep(Self.png(Self.host(SessionsRootView(state: state), size: size)), "sessions-no-sidebar-dark.png")
    }

    func testScopesSortAndPins() async throws {
        let state = await openState()
        let library = state.library
        XCTAssertEqual(library.visible.count, 3)
        XCTAssertEqual(library.count(.moments), 3)
        XCTAssertEqual(library.count(.pinned), 0)

        // People in the sidebar come from the meetings. A person scope keeps their sessions only.
        let people = LibraryOrganizer.people(library.allEntries)
        XCTAssertTrue(people.contains { $0.name == "Dana Ruiz" })
        library.organizer.scope = .person("Ari Cole")
        XCTAssertEqual(library.visible.map(\.entry.displayTitle), ["Design crit"])
        // The selection follows the scope.
        XCTAssertEqual(library.selectedEntry?.displayTitle, "Design crit")

        library.organizer.scope = .all
        library.organizer.sort = .longest
        XCTAssertEqual(library.visible.map(\.entry.durationMs), library.visible.map(\.entry.durationMs).sorted { ($0 ?? 0) > ($1 ?? 0) })
        library.organizer.sort = .title
        XCTAssertEqual(library.visible.first?.entry.displayTitle, "Design crit")

        // A pin survives a new model on the same defaults.
        let id = try XCTUnwrap(library.visible.last?.entry.id)
        library.togglePin(id)
        XCTAssertEqual(library.count(.pinned), 1)
        let again = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil), defaults: defaults)
        XCTAssertTrue(again.isPinned(id))
        library.organizer.scope = .pinned
        XCTAssertEqual(library.visible.map(\.entry.id), [id])
        state.showSidebar = true
        try keep(Self.png(Self.host(SessionsRootView(state: state), appearance: .aqua)), "sessions-pinned-light.png")
    }

    func testArrowsMoveThroughTheList() async throws {
        let window = SessionsWindow(root: root, syncQueueURL: nil)
        await window.library.refresh()
        let first = try XCTUnwrap(window.library.selection)
        XCTAssertTrue(window.handle(Self.key(125, "\u{F701}")))   // down
        XCTAssertNotEqual(window.library.selection, first)
        XCTAssertTrue(window.handle(Self.key(126, "\u{F700}")))   // up
        XCTAssertEqual(window.library.selection, first)
        XCTAssertTrue(window.handle(Self.key(126, "\u{F700}")))   // up at the top stays
        XCTAssertEqual(window.library.selection, first)
        window.close()
    }

    func testAppIconRenders() throws {
        let image = try XCTUnwrap(AppIconArt.image(size: 256))
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        try keep(try XCTUnwrap(rep.representation(using: .png, properties: [:])), "app-icon.png")
    }

    func testPickingAnotherSessionIsFast() async throws {
        let state = await openState()
        let host = Self.host(SessionsRootView(state: state))
        let other = try XCTUnwrap(state.library.hits.last)
        let start = Date()
        state.library.select(other)
        await state.open(state.library.selectedEntry)
        host.layoutSubtreeIfNeeded()
        host.display()
        let ms = Date().timeIntervalSince(start) * 1000
        XCTAssertEqual(state.review?.entry.id, other.entry.id)
        XCTAssertLessThan(ms, 300, "switching sessions took \(Int(ms)) ms")
    }

    func testTranscriptHitOpensAtTheLine() async throws {
        let state = await openState()
        state.library.query = "hosting doubled"
        // The search runs off the main thread.
        for _ in 0..<100 where state.library.hits.count != 1 { try await Task.sleep(for: .milliseconds(10)) }
        let hit = try XCTUnwrap(state.library.hits.first)
        XCTAssertEqual(hit.place, .transcript)
        state.library.select(hit)
        await state.open(state.library.selectedEntry)
        let review = try XCTUnwrap(state.review)
        XCTAssertEqual(review.currentMs, hit.offsetMs)
        XCTAssertEqual(review.activeLine.map { review.review.transcript[$0].text }, "Hosting costs doubled since October.")
        let host = Self.host(SessionsRootView(state: state))
        try keep(Self.png(host), "sessions-search-dark.png")
        try keep(Self.png(Self.host(SessionsRootView(state: state), appearance: .aqua)), "sessions-search-light.png")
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

    func testKeysDrivePlayback() async throws {
        let window = SessionsWindow(root: root, syncQueueURL: nil)
        await window.library.refresh()
        await window.state.open(window.library.selectedEntry)
        let review = try XCTUnwrap(window.state.review)
        XCTAssertTrue(window.handle(Self.key(124, "\u{F703}")))   // right arrow
        XCTAssertEqual(review.currentMs, 5_000)
        XCTAssertTrue(window.handle(Self.key(123, "\u{F702}")))   // left arrow
        XCTAssertEqual(review.currentMs, 0)
        XCTAssertTrue(window.handle(Self.key(3, "f", [.command])))
        XCTAssertEqual(window.state.focus, .library)
        XCTAssertTrue(window.handle(Self.key(53, "\u{1B}")))
        XCTAssertNil(window.state.focus)
        XCTAssertFalse(window.handle(Self.key(0, "a")))
        window.close()
    }

    func testMomentAndAgentCopy() async throws {
        let state = await openState()
        let review = try XCTUnwrap(state.review)
        review.copyMoment(review.review.markers[0])
        let text = try XCTUnwrap(NSPasteboard.general.string(forType: .string))
        XCTAssertTrue(text.contains("moment 1"))
        XCTAssertTrue(text.contains(".png"))
    }

    func testEmptyLibraryRenders() async throws {
        let empty = tempFolder()
        let library = LibraryModel(library: SessionLibrary(root: empty, syncQueueURL: nil), defaults: defaults)
        let state = SessionsState(library: library, calendarAccess: nil, storageBackend: FakeStorage())
        await library.refresh()
        XCTAssertTrue(library.hits.isEmpty)
        XCTAssertNil(state.review)
        try keep(Self.png(Self.host(SessionsRootView(state: state))), "sessions-empty-dark.png")
    }

    func testCalendarJoinsEventsWithSessions() async throws {
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil), defaults: defaults)
        let state = SessionsState(library: library, calendarAccess: FakeCalendarAccess(), storageBackend: FakeStorage())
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

        state.mode = .calendar
        let host = Self.host(SessionsRootView(state: state))
        try keep(Self.png(host), "sessions-calendar-dark.png")
        try keep(Self.png(Self.host(SessionsRootView(state: state), appearance: .aqua)), "sessions-calendar-light.png")

        state.openFromCalendar(q4.id)
        XCTAssertEqual(state.mode, .sessions)
        XCTAssertEqual(library.selection, q4.id)
    }

    func testCalendarWithoutConnectionShowsSessions() async throws {
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil), defaults: defaults)
        let state = SessionsState(library: library, calendarAccess: FakeCalendarAccess(connected: false), storageBackend: FakeStorage())
        await library.refresh()
        await state.calendar.load()
        XCTAssertEqual(state.calendar.status, .notConnected)
        XCTAssertTrue(state.calendar.items.allSatisfy { $0.eventId == nil && $0.isRecorded })
    }

    func testStoragePage() async throws {
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil), defaults: defaults)
        let fake = FakeStorage()
        let state = SessionsState(library: library, calendarAccess: nil, storageBackend: fake)
        await library.refresh()
        await state.storage.load()
        let report = try XCTUnwrap(state.storage.report)
        XCTAssertEqual(report.sessions.count, 3)
        XCTAssertEqual(state.storage.unsynced.map(\.sessionId), ["c"])
        state.mode = .storage
        let host = Self.host(SessionsRootView(state: state))
        try keep(Self.png(host), "sessions-storage-dark.png")
        try keep(Self.png(Self.host(SessionsRootView(state: state), appearance: .aqua)), "sessions-storage-light.png")

        state.storage.freeUpAll()
        for _ in 0..<100 where state.storage.notice == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(state.storage.notice, "Freed 1.2 GB. The files stay in Drive.")
        let calls = await fake.calls.value
        XCTAssertEqual(calls, ["auto"])
    }

    func testOffloadedRecordingShowsDrivePlaceholder() async throws {
        let state = await openState()
        let review = try XCTUnwrap(state.review)
        XCTAssertNil(review.offloadedRecording)
        let folder = review.review.folder
        let file = try XCTUnwrap(review.review.recording?.file)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(file))
        let manifest = #"{"files":{"\#(file)":{"fingerprint":{"size":1200000000,"modified_ms":0},"destination":"google","offloaded_at":"2026-12-17T06:00:00.000Z"}}}"#
        try Data(manifest.utf8).write(to: folder.appendingPathComponent(OffloadManifest.fileName))
        let reopened = SessionsState(library: state.library, calendarAccess: nil, storageBackend: FakeStorage())
        await reopened.open(state.library.selectedEntry)
        let r = try XCTUnwrap(reopened.review)
        XCTAssertNil(r.player)
        XCTAssertEqual(r.offloadedRecording?.size, 1_200_000_000)
        try keep(Self.png(Self.host(SessionsRootView(state: reopened), appearance: .aqua)), "sessions-in-drive-light.png")
    }

    // MARK: Helpers

    static func host<V: View>(_ view: V, size: CGSize = CGSize(width: 1320, height: 820),
                              appearance: NSAppearance.Name = .darkAqua) -> NSHostingView<V> {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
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
    func token() async throws -> String {
        guard connected else { throw CalendarModel.Problem.notConnected }
        return "token"
    }
    func connect() async throws {}
}

actor CallLog {
    var value: [String] = []
    func add(_ s: String) { value.append(s) }
}

/// A Storage backend with a fixed report.
struct FakeStorage: StorageBackend {
    let calls = CallLog()

    func report() async throws -> StorageReport {
        let json = """
        {"policy":{"keep_days":30,"min_file_bytes":20971520,"auto_offload":true},
         "total_local_bytes":2400000000,"total_offloaded_bytes":800000000,"reclaimable_bytes":1200000000,
         "sessions":[
          {"session_id":"a","folder":"/tmp/a","title":"Q4 forecast review","started_at":"2026-12-17T04:00:00.000Z","age_days":0,
           "is_old":false,"local_bytes":1100000000,"offloaded_bytes":0,"reclaimable_bytes":0,"sync_state":"done",
           "files":[{"path":"recording.mp4","size":1050000000,"kind":"recording","location":"local","reclaimable":false},
                    {"path":"moments/1.png","size":50000000,"kind":"screenshot","location":"local","reclaimable":false}]},
          {"session_id":"b","folder":"/tmp/b","title":"Kickoff","started_at":"2026-10-01T16:00:00.000Z","age_days":77,
           "is_old":true,"local_bytes":1250000000,"offloaded_bytes":0,"reclaimable_bytes":1200000000,"sync_state":"done",
           "files":[{"path":"recording.mp4","size":1200000000,"kind":"recording","location":"local","reclaimable":true},
                    {"path":"session.json","size":50000000,"kind":"text","location":"local","reclaimable":false}]},
          {"session_id":"c","folder":"/tmp/c","title":"Old planning","started_at":"2026-09-01T16:00:00.000Z","age_days":107,
           "is_old":true,"local_bytes":50000000,"offloaded_bytes":800000000,"reclaimable_bytes":0,
           "files":[{"path":"recording.mp4","size":800000000,"kind":"recording","location":"offloaded","reclaimable":false}]}
         ]}
        """
        return try AnnotateJSON.decoder().decode(StorageReport.self, from: Data(json.utf8))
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
    func syncAll(folders: [URL]) async throws -> Int? { folders.count }
}
