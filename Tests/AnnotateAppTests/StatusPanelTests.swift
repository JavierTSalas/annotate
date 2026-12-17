import AnnotateCore
import AppKit
import SwiftUI
import XCTest
@testable import AnnotateApp

/// The panel under the menu bar A, offscreen. It gets a hand-made model and
/// actions, so no test touches a real session, the settings or the pen.
///
/// Set `ANNOTATE_SNAPSHOT_DIR` to keep the PNGs.
@MainActor
final class StatusPanelTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        windows.forEach { $0.close() }
        windows = []
    }

    private func host(_ model: StatusPanelModel, _ actions: StatusPanelActions = StatusPanelActions(),
                      appearance: NSAppearance.Name = .darkAqua) -> NSHostingView<StatusPanelView> {
        let host = NSHostingView(rootView: StatusPanelView(model: model, actions: actions))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: StatusPanelView.width, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        host.display()
        windows.append(window)
        return host
    }

    func testStatusLine() {
        let m = StatusPanelModel()
        XCTAssertEqual(m.statusText, "Ready")
        m.penOn = true
        XCTAssertEqual(m.statusText, "Pen live")
        m.pending = true
        XCTAssertEqual(m.statusText, "Starting…")
        m.since = Date()
        XCTAssertEqual(m.statusText, "Stopping…")
        m.pending = false
        m.moments = 1
        XCTAssertEqual(m.statusText, "1 moment")
        m.moments = 3
        XCTAssertEqual(m.statusText, "3 moments")
    }

    /// Compact: one column, no scrolling, the width of the panel.
    func testPanelIsCompact() {
        let size = host(StatusPanelModel()).fittingSize
        XCTAssertEqual(size.width, StatusPanelView.width, accuracy: 0.5)
        XCTAssertLessThan(size.height, 300, "the panel is \(Int(size.height)) pt tall")
    }

    /// A change of the pen, the mode or the recording redraws in under 200 ms.
    func testChangesDrawWithinBudget() async throws {
        let model = StatusPanelModel()
        model.hotkey = "⌃⌥A"
        let view = host(model)
        let steps: [(String, () -> Void)] = [
            ("pen on", { model.penOn = true }),
            ("whiteboard", { model.mode = .whiteboard }),
            ("starting", { model.pending = true }),
            ("recording", { model.since = Date(timeIntervalSinceNow: -754); model.pending = false; model.moments = 4 }),
            ("stopped", { model.since = nil; model.penOn = false; model.mode = .screen }),
        ]
        for (name, change) in steps {
            try? await Task.sleep(for: .milliseconds(30))
            let start = Date()
            change()
            view.layoutSubtreeIfNeeded()
            view.display()
            let ms = Date().timeIntervalSince(start) * 1000
            print(String(format: "Status panel %@: %.1f ms", name, ms))
            XCTAssertLessThan(ms, 200, "\(name) took \(Int(ms)) ms")
        }
    }

    /// The first draw of a fresh panel, as at launch, is also under 200 ms.
    func testFirstDrawWithinBudget() {
        _ = host(StatusPanelModel())
        let start = Date()
        _ = host(StatusPanelModel())
        let ms = Date().timeIntervalSince(start) * 1000
        print(String(format: "Status panel first draw: %.1f ms", ms))
        XCTAssertLessThan(ms, 200)
    }

    func testSnapshotsInBothLooks() throws {
        let idle = StatusPanelModel()
        idle.hotkey = "⌃⌥A"
        let live = StatusPanelModel()
        live.hotkey = "⌃⌥A"
        live.penOn = true
        live.mode = .whiteboard
        live.since = Date(timeIntervalSinceNow: -754)
        live.moments = 4
        for (name, model) in [("idle", idle), ("recording", live)] {
            for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                // An open-settings action, so the footer shows both buttons.
                let view = host(model, StatusPanelActions(openSettings: {}), appearance: appearance)
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                XCTAssertGreaterThan(png.count, 3_000, "\(name)-\(look)")
                if let dir = ProcessInfo.processInfo.environment["ANNOTATE_SNAPSHOT_DIR"], !dir.isEmpty {
                    let url = URL(fileURLWithPath: dir).appendingPathComponent("status-panel-\(name)-\(look).png")
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try png.write(to: url)
                }
            }
        }
    }
}
