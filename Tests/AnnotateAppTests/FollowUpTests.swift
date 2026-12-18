import AnnotateCore
import AppKit
import SwiftUI
import XCTest
@testable import AnnotateApp

/// The follow-ups of the summary: what an agent settles through the MCP server shows in the
/// Summary panel with the link of its fix, and the person settles a line with a click.
@MainActor
final class FollowUpTests: XCTestCase {
    private var root: URL!
    private var settings: SettingsStore!
    private var defaults: UserDefaults!

    static let first = "Fix the legend that covers the totals of the chart"
    static let second = "Send the cost per region to Dana"
    static let commit = "https://github.com/JavierTSalas/annotate/commit/958e838d4b1f6f0c7a2e9b3c5d1a0f4e6b7c8d9e"

    override func setUp() async throws {
        root = tempFolder()
        setenv("ANNOTATE_SETTINGS_FILE", root.appendingPathComponent("settings.json").path, 1)
        settings = SettingsStore(url: root.appendingPathComponent("settings.json"))
        PosterStore.shared = PosterStore(folder: tempFolder())
        defaults = UserDefaults(suiteName: "annotate.tests.\(UUID().uuidString)")
        try await SessionsDemo.write(into: root)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// The demo call, open, with a summary that has two follow-ups.
    private func openCall() async throws -> (SessionsState, ReviewModel) {
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil), defaults: defaults)
        let state = SessionsState(library: library, settings: settings, calendarAccess: nil, storageBackend: FakeStorage(),
                                  background: false, dictionaryStore: nil)
        await state.library.refresh()
        let call = try XCTUnwrap(state.library.visible.first { $0.entry.displayTitle == "Q4 forecast review" }?.entry)
        try SessionInsights(
            model: "device", generatedAt: .now(), source: "test",
            summary: "Hosting costs doubled since October. The team moves the batch jobs to cheaper machines and wants the forecast per region.",
            topics: ["Hosting costs", "Forecast"], tags: ["budget", "q4"],
            actionItems: [Self.first, Self.second]).save(folder: call.folder)
        await state.library.refresh()
        await state.open(id: call.id)
        let review = try XCTUnwrap(state.review)
        for hit in state.library.visible.prefix(6) { _ = await PosterStore.shared.image(hit.entry) }
        return (state, review)
    }

    /// What an agent does through `update_action_item` with `id` F1, a status and a link.
    private func settleAsAnAgent(_ folder: URL, _ ref: String = "F1", note: String = "The legend sits under the chart now.") throws {
        let session = try AgentSession(folder: folder)
        let item = try WorkStore.adopt(followUp: ref, by: "claude-code", in: session)
        var change = WorkStore.ItemChange()
        change.status = .done
        change.note = note
        change.by = "claude-code"
        _ = try WorkStore.change(item.id, change, fix: Self.commit, in: session)
    }

    func testTheWordsOfALink() {
        XCTAssertEqual(FixLink.label(Self.commit), "Fixed in 958e838")
        XCTAssertEqual(FixLink.label("https://github.com/JavierTSalas/annotate/pull/70"), "PR 70")
        XCTAssertEqual(FixLink.label("https://github.com/JavierTSalas/annotate/pull/70/files"), "PR 70")
        XCTAssertEqual(FixLink.label("https://gitlab.com/a/b/-/merge_requests/12"), "PR 12")
        XCTAssertEqual(FixLink.label("https://github.com/JavierTSalas/annotate/issues/9"), "Issue 9")
        XCTAssertEqual(FixLink.label("https://www.linear.app/team/issue/ANN-12"), "linear.app")
        XCTAssertEqual(FixLink.label(" https://example.com/commit/not-a-hash "), "example.com")
        XCTAssertEqual(FixLink.label("see the branch"), "see the branch")
        // Only a web link opens: the text comes from an agent.
        XCTAssertNotNil(FixLink.url(Self.commit))
        XCTAssertNil(FixLink.url("file:///etc/passwd"))
        XCTAssertNil(FixLink.url("javascript:alert(1)"))
        XCTAssertNil(FixLink.url("see the branch"))
    }

    func testAFollowUpThatAnAgentSettlesShowsDoneWithItsLink() async throws {
        let (state, review) = try await openCall()
        XCTAssertEqual(review.tab, .summary)
        var ups = review.work.followUps(of: review.entry.insights)
        XCTAssertEqual(ups.map(\.id), ["F1", "F2"])
        XCTAssertEqual(ups.map(\.status), [.open, .open])
        XCTAssertNil(FollowUps.outcome(ups[0]))
        XCTAssertEqual(FollowUps.spoken(ups[0]), "Open")
        let before = try SessionsWindowTests.png(SessionsWindowTests.host(SessionsRootView(state: state)))

        // The agent writes `work.json`. The open window reads it at its next look, with no click.
        try settleAsAnAgent(review.entry.folder)
        await review.work.check()
        ups = review.work.followUps(of: review.entry.insights)
        XCTAssertEqual(ups.map(\.status), [.done, .open])
        XCTAssertEqual(ups[0].link, Self.commit)
        XCTAssertEqual(ups[0].by, "claude-code")
        XCTAssertEqual(ups[0].note, "The legend sits under the chart now.")
        XCTAssertEqual(FollowUps.outcome(ups[0]), "Done by Claude Code")
        XCTAssertEqual(FollowUps.spoken(ups[0]), "Done by Claude Code, Fixed in 958e838")
        XCTAssertEqual(review.tab, .summary, "the panel that the person reads stays")

        for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let host = SessionsWindowTests.host(SessionsRootView(state: state), appearance: appearance)
            let png = try SessionsWindowTests.png(host)
            XCTAssertLessThan(try SessionsWindowTests.holes(png), 0.02, look)
            try keep(png, "session-follow-up-\(look).png")
            if look == "dark" {
                XCTAssertGreaterThan(try SessionsWindowTests.difference(before, png, rightOf: 0.5), 0.001, "the done line shows")
            }
        }

        try keep(SessionsWindowTests.png(SessionsWindowTests.host(
            FollowUps(items: ups).padding(16).background(Palette.ground), size: CGSize(width: 420, height: 220))), "follow-ups-card-dark.png")
    }

    func testTheChipOpensTheLinkOfTheFixAndNothingElse() throws {
        var opened: [URL] = []
        FixLinkChip(link: Self.commit, open: { opened.append($0) }).press()
        XCTAssertEqual(opened.map(\.absoluteString), [Self.commit])
        // An agent writes the link. A file or a script in it never opens.
        for bad in ["file:///Applications/Calculator.app", "javascript:alert(1)", "see the branch", ""] {
            FixLinkChip(link: bad, open: { opened.append($0) }).press()
        }
        XCTAssertEqual(opened.count, 1)
        // Both kinds of chip draw.
        for (name, link) in [("link", Self.commit), ("text", "see the branch")] {
            let host = SessionsWindowTests.host(FixLinkChip(link: link).padding(10).background(Palette.ground), size: CGSize(width: 200, height: 44))
            try keep(SessionsWindowTests.png(host), "fix-chip-\(name).png")
        }
    }

    func testAClickOfThePersonSettlesALineAtOnce() async throws {
        let (_, review) = try await openCall()
        let work = review.work
        let line = try XCTUnwrap(work.followUps(of: review.entry.insights).last)
        XCTAssertEqual(line.text, Self.second)

        let start = Date()
        work.setFollowUp(line, to: .done)
        // The line shows done before the file is written.
        var shown = try XCTUnwrap(work.followUps(of: review.entry.insights).last)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.2)
        XCTAssertEqual(shown.status, .done)
        XCTAssertEqual(FollowUps.outcome(shown), "Done by you")

        await work.saved()
        shown = try XCTUnwrap(work.followUps(of: review.entry.insights).last)
        XCTAssertEqual(shown.status, .done)
        XCTAssertNil(shown.link)
        XCTAssertEqual(shown.by, WorkBoard.me)
        let file = try XCTUnwrap(WorkModel.read(review.entry.folder))
        XCTAssertEqual(file.items.count, 1)
        XCTAssertEqual(file.items[0].followUp, Self.second)
        XCTAssertEqual(file.items[0].status, .done)
        XCTAssertEqual(file.items[0].createdBy, WorkBoard.me)

        // A second click opens it again, on the same item.
        work.setFollowUp(shown, to: .open)
        XCTAssertEqual(work.followUps(of: review.entry.insights).last?.status, .open)
        await work.saved()
        let again = try XCTUnwrap(WorkModel.read(review.entry.folder))
        XCTAssertEqual(again.items.count, 1)
        XCTAssertEqual(again.items[0].status, .open)
        XCTAssertEqual(work.followUps(of: review.entry.insights).map(\.status), [.open, .open])
        XCTAssertNil(work.lastError)
    }

    func testAnAgentAndThePersonWorkOnTheSameLines() async throws {
        let (_, review) = try await openCall()
        let work = review.work
        try settleAsAnAgent(review.entry.folder)
        await work.check()
        // The person opens the line of the agent again: its item stays, the link of the old fix too.
        let done = try XCTUnwrap(work.followUps(of: review.entry.insights).first)
        work.setFollowUp(done, to: .open)
        await work.saved()
        let ups = work.followUps(of: review.entry.insights)
        XCTAssertEqual(ups.map(\.status), [.open, .open])
        XCTAssertEqual(ups[0].item, "A1")
        XCTAssertNil(FollowUps.outcome(ups[0]), "an open line says nothing of an old fix")
        XCTAssertEqual(WorkModel.read(review.entry.folder)?.items.count, 1)
    }

    // MARK: Helpers

    private func keep(_ png: Data, _ name: String) throws {
        XCTAssertGreaterThan(png.count, 5_000, name)
        guard let dir = ProcessInfo.processInfo.environment["ANNOTATE_SNAPSHOT_DIR"] else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url)
    }
}
