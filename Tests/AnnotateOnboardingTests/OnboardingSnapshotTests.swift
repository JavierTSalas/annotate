import AnnotateCore
import AppKit
import SwiftUI
import XCTest
@testable import AnnotateApp

/// Renders each onboarding step and each Settings pane offscreen.
///
/// Set `ANNOTATE_SNAPSHOT_DIR` to keep the PNGs. The test checks that each
/// view lays out at its design size and draws something. It also measures the
/// time of a step change, which must stay far below the 300 ms budget.
@MainActor
final class OnboardingSnapshotTests: XCTestCase {
    private var settingsFile: URL!

    override func setUp() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-onboarding-\(UUID().uuidString)")
        settingsFile = dir.appendingPathComponent("settings.json")
        setenv("ANNOTATE_SETTINGS_FILE", settingsFile.path, 1)
    }

    func testEveryStepRendersAtTheDesignSize() throws {
        for step in OnboardingStep.allCases {
            var flow = OnboardingFlow(start: step)
            flow.hasDrawn = step != .draw
            let model = OnboardingModel(flow: flow)
            let png = try render(OnboardingView(model: model), size: CGSize(width: 560, height: 520))
            try keep(png, name: "onboarding-\(step.number)-\(step.rawValue).png")
        }
    }

    func testEverySettingsPaneRenders() throws {
        for pane in SettingsWindow.Pane.allCases {
            let view = SettingsPaneView(pane: pane, store: SettingsStore.shared)
            let png = try render(view, size: nil, appearance: .aqua)
            try keep(png, name: "settings-\(pane.rawValue).png")
            let dark = try render(view, size: nil, appearance: .darkAqua)
            try keep(dark, name: "settings-\(pane.rawValue)-dark.png")
        }
    }

    func testAStepChangeIsFast() throws {
        let model = OnboardingModel(flow: OnboardingFlow(start: .hotkey))
        let host = NSHostingView(rootView: OnboardingView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 560, height: 520)
        host.layoutSubtreeIfNeeded()
        let start = Date()
        model.next()
        host.layoutSubtreeIfNeeded()
        host.display()
        let ms = Date().timeIntervalSince(start) * 1000
        XCTAssertEqual(model.step, .screenRecording)
        XCTAssertLessThan(ms, 100, "a step change took \(Int(ms)) ms")
    }

    func testSettingsWritesReachTheFile() throws {
        let store = SettingsStore(url: settingsFile)
        try store.set(.expirySeconds, to: "30")
        XCTAssertEqual(try AnnotateSettings.load(from: settingsFile).expirySeconds, 30)
        // Another process (the CLI) changes the file. The store reloads it.
        var s = try AnnotateSettings.load(from: settingsFile)
        s.hotkey = "ctrl+opt+k"
        try s.save(to: settingsFile)
        store.reloadFromDisk()
        XCTAssertEqual(store.settings.hotkey, "ctrl+opt+k")
    }

    func testHotkeyTryoutStates() {
        XCTAssertEqual(HotkeyTryout.state(down: false, wheel: false, pen: false, tried: false), .idle)
        XCTAssertEqual(HotkeyTryout.state(down: true, wheel: false, pen: true, tried: true), .pressed)
        XCTAssertEqual(HotkeyTryout.state(down: true, wheel: true, pen: true, tried: true), .wheel)
        XCTAssertEqual(HotkeyTryout.state(down: false, wheel: false, pen: true, tried: true), .penOn)
        XCTAssertEqual(HotkeyTryout.state(down: false, wheel: false, pen: false, tried: true), .penOff)
        let tryout = HotkeyTryout()
        XCTAssertEqual(tryout.lit(for: .default), [false, false, false], "one flag for each key cap")
    }

    func testBrowserCheckDoesNotAsk() {
        // `ask: false` must return at once and show nothing, also for an app that is not installed.
        let status = BrowserAutomation.check(bundleID: "com.example.not-installed", ask: false)
        XCTAssertNotEqual(status, .granted)
    }

    func testClosingTheWindowDoesNotShowOnboardingAgain() throws {
        let model = OnboardingModel(flow: OnboardingFlow(start: .hotkey))
        model.started()
        XCTAssertFalse(model.store.settings.onboardingCompleted)
        model.windowClosed()
        XCTAssertTrue(model.store.settings.onboardingCompleted)
        XCTAssertNil(OnboardingFlow.resume(settings: model.store.settings, facts: .init()))
    }

    // MARK: Helpers

    private func render<V: View>(_ view: V, size: CGSize?, appearance: NSAppearance.Name = .darkAqua) throws -> Data {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: appearance)
        let fitting = size ?? host.fittingSize
        XCTAssertGreaterThan(fitting.height, 50)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: fitting), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: fitting)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func keep(_ png: Data, name: String) throws {
        XCTAssertGreaterThan(png.count, 2_000, name)
        guard let dir = ProcessInfo.processInfo.environment["ANNOTATE_SNAPSHOT_DIR"] else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url)
    }
}
