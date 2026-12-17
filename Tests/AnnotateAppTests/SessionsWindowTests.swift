import AnnotateCore
import AppKit
import SwiftUI
import XCTest
@testable import AnnotateApp

/// Workstream L, sessions app: the Sessions window, offscreen.
///
/// Set `ANNOTATE_SNAPSHOT_DIR` to keep the PNGs.
@MainActor
final class SessionsWindowTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = tempFolder()
        // Keep the real settings file untouched. Smart search stays off.
        setenv("ANNOTATE_SETTINGS_FILE", root.appendingPathComponent("settings.json").path, 1)
        try SessionsDemo.write(into: root)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func openState() async -> SessionsState {
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil))
        let state = SessionsState(library: library)
        await library.refresh()
        await state.open(library.selectedEntry)
        return state
    }

    func testOpensTheLibraryAndTheNewestSessionWithinBudget() async throws {
        let start = Date()
        let state = await openState()
        let host = Self.host(SessionsRootView(state: state))
        let ms = Date().timeIntervalSince(start) * 1000
        XCTAssertLessThan(ms, 300, "library and first review took \(Int(ms)) ms")

        XCTAssertEqual(state.library.hits.count, 3)
        let review = try XCTUnwrap(state.review)
        XCTAssertEqual(review.entry.displayTitle, "Q4 forecast review")
        XCTAssertEqual(review.entry.people.count, 3)
        XCTAssertEqual(review.review.markers.count, 4)
        try keep(Self.png(host), "sessions-window.png")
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
        try keep(Self.png(host), "sessions-search.png")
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
        let library = LibraryModel(library: SessionLibrary(root: empty, syncQueueURL: nil))
        let state = SessionsState(library: library)
        await library.refresh()
        XCTAssertTrue(library.hits.isEmpty)
        XCTAssertNil(state.review)
        try keep(Self.png(Self.host(SessionsRootView(state: state))), "sessions-empty.png")
    }

    // MARK: Helpers

    static func host<V: View>(_ view: V, size: CGSize = CGSize(width: 1280, height: 820)) -> NSHostingView<V> {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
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
