import AnnotateCore
import AppKit
import SwiftUI
import XCTest
@testable import AnnotateApp

/// The Dictionary page, on a dictionary in a temporary folder. It never reads the real one.
@MainActor
final class DictionaryViewTests: XCTestCase {
    private var folder: URL!
    private var store: DictionaryStore!
    private let t0 = UTCStamp("2026-12-17T05:00:00.000Z")!

    override func setUp() async throws {
        folder = tempFolder()
        store = DictionaryStore(url: folder.appendingPathComponent("dictionary.json"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func model() async -> DictionaryModel {
        let m = DictionaryModel(store: store)
        let start = t0
        m.now = { start }
        await m.refresh()
        return m
    }

    /// A suggestion, an agent word, an active word of the person and an ignored one.
    private func seed() throws {
        try store.update { d in
            _ = try d.add("kubectl", kind: .code, soundsLike: ["cube cuddle"], by: .person, now: t0)
            _ = try d.add("Rummage", kind: .product, by: .agent("Claude Code"), now: t0)
            for s in ["s1", "s2"] { _ = d.observe(.init(text: "OpenRouter", kind: .product, source: .screen, session: s), now: t0) }
            _ = try d.add("Ainer", by: .person, now: t0)
            var u = SmartDictionary.TermUpdate()
            u.state = .ignored
            _ = try d.update("Ainer", u, by: .person, now: t0)
        }
    }

    func testTabsShowTheirWords() async throws {
        try seed()
        let m = await model()
        XCTAssertEqual(m.rows.map(\.text).sorted(), ["Rummage", "kubectl"])
        m.tab = .new
        XCTAssertEqual(m.rows.map(\.text), ["OpenRouter"])
        XCTAssertEqual(m.newCount, 1, "The sidebar badge")
        m.tab = .ignored
        XCTAssertEqual(m.rows.map(\.text), ["Ainer"])
        m.tab = .agents
        XCTAssertEqual(m.changeRows.map(\.term), ["Rummage"])
        XCTAssertEqual(m.changeRows.first?.by, "Claude Code")

        m.tab = .active
        m.query = "cube"
        XCTAssertEqual(m.rows.map(\.text), ["kubectl"], "A heard form finds its word")
    }

    func testAcceptIgnoreAndUndoReachTheFile() async throws {
        try seed()
        let m = await model()
        let open = try XCTUnwrap(m.dictionary.term("OpenRouter")).id
        m.accept([open])
        XCTAssertEqual(m.term(open)?.state, .active, "At once on the screen")
        await m.settle()
        XCTAssertEqual(store.load().term("OpenRouter")?.state, .active, "And in the file")
        XCTAssertEqual(m.undo?.text, "Accepted OpenRouter")

        m.undoLast()
        await m.settle()
        XCTAssertEqual(store.load().term("OpenRouter")?.state, .suggested)
        XCTAssertNil(m.undo)

        m.ignore([open])
        await m.settle()
        XCTAssertEqual(store.load().term("OpenRouter")?.state, .ignored)
        XCTAssertEqual(store.load().term("OpenRouter")?.ignoredBy, "me", "An agent cannot bring it back")
    }

    func testAddPinRenameAndRemoveCanBeUndone() async throws {
        let m = await model()
        m.add("Dana Ruiz", kind: .person, heardAs: "ainer, dana roos")
        await m.settle()
        let dana = try XCTUnwrap(store.load().term("Dana Ruiz"))
        XCTAssertEqual(dana.kind, .person)
        XCTAssertEqual(dana.soundsLike, ["ainer", "dana roos"])
        XCTAssertTrue(dana.isProtected, "A word that the person typed is safe from agents")

        m.pin(dana.id, true)
        m.rename(dana.id, to: "Dana Ruiz-Ortega")
        await m.settle()
        XCTAssertEqual(store.load().terms.map(\.text), ["Dana Ruiz-Ortega"])
        XCTAssertTrue(store.load().terms[0].pinned)
        m.undoLast()
        await m.settle()
        XCTAssertEqual(store.load().terms.map(\.text), ["Dana Ruiz"], "Undo of a rename brings the old word back")

        m.remove([dana.id])
        await m.settle()
        XCTAssertTrue(store.load().terms.isEmpty)
        m.undoLast()
        await m.settle()
        XCTAssertEqual(store.load().term("Dana Ruiz")?.pinned, true)
    }

    func testAnAgentChangeCanBeUndone() async throws {
        try seed()
        let m = await model()
        let change = try XCTUnwrap(m.agentChanges.first)
        m.undoAgent(change)
        await m.settle()
        XCTAssertNil(store.load().term("Rummage"), "The word that the agent added goes")
        XCTAssertTrue(m.agentChanges.isEmpty)
    }

    func testARefusedStepSaysWhyAndChangesNothing() async throws {
        let m = await model()
        m.add("   ", kind: .other, heardAs: "")
        XCTAssertNotNil(m.problem)
        XCTAssertNil(m.undo)
        await m.settle()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
    }

    func testAWindowWithNoStoreReadsNothing() async {
        let m = DictionaryModel(store: nil)
        await m.refresh()
        XCTAssertFalse(m.loaded)
        m.add("kubectl", kind: .code, heardAs: "")
        XCTAssertEqual(m.dictionary.terms.map(\.text), ["kubectl"], "It still shows, and writes no file")
    }

    func testInteractionsOn500WordsStayUnderBudget() async throws {
        try store.update { d in
            for n in 0..<500 {
                _ = try d.add("Term\(n)x", kind: .product, soundsLike: ["heard \(n) form"], by: n % 2 == 0 ? .person : .agent("codex"), now: t0)
            }
            for n in 0..<60 {
                for s in ["s1", "s2"] { _ = d.observe(.init(text: "Suggested\(n)q", kind: .other, source: .screen, session: s), now: t0) }
            }
        }
        let m = await model()
        XCTAssertEqual(m.activeCount, 500)
        let host = SessionsWindowTests.host(DictionaryView(model: m) { _ in }.tint(Palette.coral))
        func measure(_ name: String, _ change: () async -> Void) async {
            host.layoutSubtreeIfNeeded()
            host.display()
            let start = Date()
            await change()
            host.layoutSubtreeIfNeeded()
            host.display()
            let ms = Date().timeIntervalSince(start) * 1000
            print(String(format: "Interaction dictionary %@: %.1f ms", name, ms))
            XCTAssertLessThan(ms, SessionsWindowTests.interactionBudgetMs, "\(name) took \(Int(ms)) ms")
        }
        for tab in DictionaryModel.Tab.allCases { await measure("tab \(tab.rawValue)") { m.tab = tab } }
        m.tab = .active
        for n in 1..."term42".count { await measure("search key \(n)") { m.query = String("term42".prefix(n)) } }
        await measure("clear search") { m.query = "" }
        let first = try XCTUnwrap(m.rows.first).id
        await measure("select") { m.selection = [first] }
        await measure("ignore") { m.ignore([first]) }
        await measure("undo") { m.undoLast() }
        m.tab = .new
        let suggestion = try XCTUnwrap(m.rows.first).id
        await measure("accept") { m.accept([suggestion]) }
        await m.settle()
    }
}
