import XCTest
@testable import AnnotateCore

final class ScreenContextTests: XCTestCase {
    private let docs = ScreenContext(app: "Google Chrome", bundleId: "com.google.Chrome",
                                     window: "Q3 plan - Google Docs", url: "https://docs.google.com/d/1")
    private let slack = ScreenContext(app: "Slack", bundleId: "com.tinyspeck.slackmacgap", window: "general")

    func testJSONUsesSnakeCaseAndSkipsMissingFields() throws {
        let text = String(decoding: try AnnotateJSON.encoder(pretty: false).encode(slack), as: UTF8.self)
        XCTAssertTrue(text.contains("\"bundle_id\":\"com.tinyspeck.slackmacgap\""), text)
        XCTAssertFalse(text.contains("url"), text)
        XCTAssertEqual(try AnnotateJSON.decoder().decode(ScreenContext.self, from: Data(text.utf8)), slack)
    }

    func testCleaningAndSummary() {
        XCTAssertNil(ScreenContext(window: "   ").window)
        XCTAssertEqual(ScreenContext(window: String(repeating: "x", count: 900)).window?.count, 500)
        XCTAssertEqual(docs.summary, "Google Chrome · Q3 plan - Google Docs · https://docs.google.com/d/1")
        XCTAssertTrue(ScreenContext().isEmpty)
    }

    func testTrackerReportsTheFirstScreenAndDebouncesChanges() {
        var t = ScreenContextTracker(debounceMs: 1_500)
        XCTAssertEqual(t.observe(docs, at: 0), docs)
        XCTAssertNil(t.observe(docs, at: 2_000))
        // A quick switch away and back reports nothing.
        XCTAssertNil(t.observe(slack, at: 4_000))
        XCTAssertNil(t.observe(docs, at: 5_000))
        XCTAssertNil(t.observe(slack, at: 6_000))
        XCTAssertNil(t.observe(slack, at: 7_499))
        XCTAssertEqual(t.observe(slack, at: 7_500), slack)
        XCTAssertEqual(t.current, slack)
        XCTAssertNil(t.observe(ScreenContext(), at: 9_000), "an empty poll is ignored")
        t.reset()
        XCTAssertEqual(t.observe(docs, at: 10_000), docs)
    }

    func testStoreRecordsScreensAndMomentScreenAndRebuildKeepsThem() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("screen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let anchor = ClockAnchor(utc: UTCStamp("2026-12-17T06:00:00.000Z")!, monotonicMs: 1_000)
        let store = try SessionStore(root: root, anchor: anchor, title: "Screens")
        try store.screenChanged(docs, atMonotonicMs: 1_500)
        try store.screenChanged(ScreenContext(), atMonotonicMs: 1_600)
        try store.screenChanged(slack, atMonotonicMs: 4_000)
        var engine = AnnotationEngine()
        _ = engine.setPen(armed: true, at: 4_100)
        _ = engine.strokeBegan(at: 4_200)
        _ = engine.strokeEnded(points: [InkPoint(x: 0.1, y: 0.1), InkPoint(x: 0.2, y: 0.2)], at: 4_300)
        let draft = try XCTUnwrap(engine.finish().compactMap { e -> MomentDraft? in
            if case .momentClosed(let d) = e { return d } else { return nil }
        }.first)
        let moment = try store.commit(draft, screen: slack)
        XCTAssertEqual(moment.screen, slack)
        let manifest = try store.finish(atMonotonicMs: 5_000)
        XCTAssertEqual(manifest.screens?.map(\.app), ["Google Chrome", "Slack"])
        XCTAssertEqual(manifest.screens?.first?.at.rfc3339, "2026-12-17T06:00:00.500Z")

        let md = try String(contentsOf: store.folder.appendingPathComponent(SessionStore.markdownName), encoding: .utf8)
        XCTAssertTrue(md.contains("- On screen: Slack · general"), md)
        XCTAssertTrue(md.contains("## Screens"), md)

        try FileManager.default.removeItem(at: store.folder.appendingPathComponent(SessionStore.manifestName))
        let rebuilt = try SessionStore.rebuild(folder: store.folder)
        XCTAssertEqual(rebuilt.screens, manifest.screens)
        XCTAssertEqual(rebuilt.moments.first?.screen, slack)
        XCTAssertTrue(SessionVerifier.verify(folder: store.folder).isValid)
    }

    func testOldManifestWithoutScreensStillDecodes() throws {
        let m = SessionManifest(id: "x", startedAt: UTCStamp("2026-12-17T06:00:00Z")!)
        var json = String(decoding: try AnnotateJSON.encoder().encode(m), as: UTF8.self)
        json = json.replacingOccurrences(of: "\"screens\"", with: "\"ignored\"")
        XCTAssertNil(try AnnotateJSON.decoder().decode(SessionManifest.self, from: Data(json.utf8)).screens)
    }

    func testSettingIsOnByDefaultAndSettable() throws {
        var s = AnnotateSettings()
        XCTAssertTrue(s.recordScreenContext)
        try s.set(.recordScreenContext, to: "false")
        XCTAssertFalse(s.recordScreenContext)
        let decoded = try AnnotateJSON.decoder().decode(AnnotateSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(decoded.recordScreenContext)
    }
}
