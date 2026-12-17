import AnnotateCore
import AnnotateSpeech
import AppKit
import SwiftUI
import XCTest
@testable import AnnotateApp

/// A model on no disk and no network. The test says when bytes arrive and how the download ends.
private final class FakeSpeechModel: SpeechModelInstalling, @unchecked Sendable {
    let downloadBytes: Int64 = 632_000_000
    private let lock = NSLock()
    private var _downloads = 0, _installed = false, _bytes: Int64 = 0, _script: [Step] = []

    enum Step { case to(Double), prepare, fail(String), waitForCancel }

    var downloads: Int { lock.withLock { _downloads } }
    var script: [Step] { get { lock.withLock { _script } } set { lock.withLock { _script = newValue } } }
    var installed: Bool { get { lock.withLock { _installed } } set { lock.withLock { _installed = newValue; _bytes = newValue ? downloadBytes : 0 } } }

    func isInstalled() -> Bool { installed }
    func bytesOnDisk() -> Int64 { lock.withLock { _bytes } }

    func download(progress: @escaping @Sendable (SpeechModelProgress) -> Void) async throws {
        let steps = lock.withLock { _downloads += 1; return _script }
        for step in steps {
            try Task.checkCancellation()
            switch step {
            case .to(let f):
                lock.withLock { _bytes = Int64(Double(downloadBytes) * f) }
                progress(SpeechModelProgress(.downloading, fraction: f))
            case .prepare: progress(SpeechModelProgress(.preparing, fraction: 1))
            case .fail(let why): throw TranscriptionError.modelDownloadFailed(why)
            case .waitForCancel: try await Task.sleep(for: .seconds(60))
            }
        }
        installed = true
    }

    func remove() async throws { installed = false }
}

@MainActor
final class SpeechModelTests: XCTestCase {
    private var fake: FakeSpeechModel!
    private var center: SpeechModelCenter!
    private var live: SpeechModelCenter!

    override func setUp() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-speech-\(UUID().uuidString)")
        setenv("ANNOTATE_SETTINGS_FILE", dir.appendingPathComponent("settings.json").path, 1)
        fake = FakeSpeechModel()
        center = SpeechModelCenter(model: fake)
        live = SpeechModelCenter.shared
        SpeechModelCenter.shared = center
    }

    override func tearDown() async throws {
        center.cancel()
        SpeechModelCenter.shared = live
        SettingsStore.shared.update { $0.speechEngine = .parakeet }
    }

    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<200 { if done() { return }; try await Task.sleep(for: .milliseconds(10)) }
        XCTFail("waited 2 s for: \(what)")
    }

    func testATestRunNeverSeesTheRealModel() async {
        XCTAssertFalse(live.isReady)
        XCTAssertEqual(live.bytesOnDisk, 0)
        live.download()
        await live.settle()
        XCTAssertFalse(live.isReady)
    }

    func testNothingDownloadsWithoutTheClick() async throws {
        let model = OnboardingModel(flow: OnboardingFlow(start: .speech))
        _ = try draw(OnboardingView(model: model), Self.step)
        _ = try draw(SettingsPaneView(pane: .recording, store: .shared), nil)
        center.refresh()
        model.next()
        XCTAssertEqual(model.step, .context, "Not Now moves on")
        XCTAssertEqual(fake.downloads, 0)
        XCTAssertEqual(center.state, .absent)
    }

    func testADownloadRunsOnWhileThePersonGoesOn() async throws {
        fake.script = [.to(0.1), .waitForCancel]
        let model = OnboardingModel(flow: OnboardingFlow(start: .speech))
        center.download()
        center.download()
        try await wait("progress") { self.center.state == .downloading(SpeechModelProgress(.downloading, fraction: 0.1)) }
        XCTAssertEqual(fake.downloads, 1, "a second click starts no second download")
        model.next()
        XCTAssertEqual(model.step, .context)
        XCTAssertTrue(center.isDownloading)
    }

    func testTheDownloadEndsReadyAndCanBeRemoved() async throws {
        fake.script = [.to(0.5), .to(1), .prepare]
        center.download()
        await center.settle()
        XCTAssertEqual(center.state, .ready)
        XCTAssertEqual(center.bytesOnDisk, 632_000_000)
        center.remove()
        await center.settle()
        XCTAssertEqual(center.state, .absent)
        XCTAssertFalse(fake.installed)
        XCTAssertEqual(fake.downloads, 1, "Remove starts no new download")
    }

    func testCancelKeepsThePartAndTheNextOneGoesOn() async throws {
        fake.script = [.to(0.34), .waitForCancel]
        center.download()
        try await wait("a third") { self.fake.bytesOnDisk() > 0 && self.center.isDownloading }
        center.cancel()
        XCTAssertEqual(center.state, .absent, "Cancel answers at once")
        XCTAssertTrue(center.hasPart)
        XCTAssertEqual(SpeechModelCopy.button(center), "Continue Download")
        fake.script = [.to(1)]
        center.download()
        await center.settle()
        XCTAssertEqual(center.state, .ready)
        XCTAssertEqual(fake.downloads, 2)
    }

    func testAFailureSaysWhyAndCanBeTriedAgain() async throws {
        fake.script = [.to(0.2), .fail("The network connection was lost.")]
        center.download()
        await center.settle()
        XCTAssertEqual(center.state, .failed("The network connection was lost."))
        XCTAssertEqual(SpeechModelCopy.button(center), "Try Again")
        fake.script = [.to(1)]
        center.download()
        await center.settle()
        XCTAssertTrue(center.isReady)
    }

    func testTheWordsSayWhichRecognizerWorksAndWhy() {
        var s = AnnotateSettings()
        XCTAssertEqual(s.speechEngine, .parakeet)
        XCTAssertEqual(SpeechModelCopy.inUse(s, center: center), "Annotate uses Apple's recognizer, because Parakeet Ultra is not on this Mac.")
        fake.installed = true
        center.refresh()
        XCTAssertEqual(SpeechModelCopy.inUse(s, center: center), "Annotate uses Parakeet Ultra.")
        center.fellBack(TranscriptionError.modelMissing("Parakeet Ultra"))
        XCTAssertTrue(SpeechModelCopy.inUse(s, center: center).hasPrefix("Parakeet Ultra did not run for the last recording"))
        s.speechEngine = .apple
        XCTAssertEqual(SpeechModelCopy.inUse(s, center: center), "Annotate uses Apple's recognizer, as you chose.")
        let other = SpeechModelCenter(model: fake, canRun: { _ in false })
        XCTAssertTrue(SpeechModelCopy.inUse(AnnotateSettings(), center: other).contains("cannot run on this Mac in this language"))
        XCTAssertEqual(SpeechModelCopy.progress(SpeechModelProgress(.downloading, fraction: 0.34), total: 632_000_000), "215 of 632 MB")
    }

    /// Each state, in onboarding and in Settings, light and dark. Each change is fast.
    func testEveryStateRendersAndAnswersFast() async throws {
        let model = OnboardingModel(flow: OnboardingFlow(start: .speech))
        let step = host(OnboardingView(model: model), Self.step, .darkAqua)
        let stepLight = host(OnboardingView(model: model), Self.step, .aqua)
        let light = host(SettingsPaneView(pane: .recording, store: .shared).frame(width: 640), nil, .aqua)
        let dark = host(SettingsPaneView(pane: .recording, store: .shared).frame(width: 640), nil, .darkAqua)
        func keepAll(_ name: String) throws {
            try keep(step, "onboarding-6-speech-\(name).png")
            try keep(stepLight, "onboarding-6-speech-\(name)-light.png")
            try keep(light, "settings-recording-speech-\(name).png")
            try keep(dark, "settings-recording-speech-\(name)-dark.png")
        }
        func timed(_ name: String, _ change: () -> Void) {
            let start = Date()
            change()
            for h in [step, light] { h.layoutSubtreeIfNeeded(); h.display() }
            let ms = Date().timeIntervalSince(start) * 1000
            print("Interaction speech \(name): \(Int(ms)) ms")
            XCTAssertLessThan(ms, 200, name)
        }
        try keepAll("absent")
        fake.script = [.to(0.34), .waitForCancel]
        timed("download") { center.download() }
        try await wait("a third") { self.center.state == .downloading(SpeechModelProgress(.downloading, fraction: 0.34)) }
        try keepAll("downloading")
        timed("cancel") { center.cancel() }
        try keepAll("stopped")
        fake.script = [.fail("The network connection was lost.")]
        center.download()
        await center.settle()
        try keepAll("failed")
        fake.script = [.to(1)]
        center.download()
        await center.settle()
        try keepAll("ready")
        timed("choose apple") { SettingsStore.shared.update { $0.speechEngine = .apple } }
        timed("next step") { model.next() }
        timed("remove") { center.remove() }
    }

    // MARK: Drawing

    private static let step = CGSize(width: 560, height: 520)
    private var windows: [NSWindow] = []

    private func host<V: View>(_ view: V, _ size: CGSize?, _ look: NSAppearance.Name) -> NSView {
        let h = NSHostingView(rootView: view)
        h.appearance = NSAppearance(named: look)
        let frame = NSRect(origin: .zero, size: size ?? CGSize(width: h.fittingSize.width, height: h.fittingSize.height + 140))
        let w = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = h.appearance
        w.contentView = h
        h.frame = frame
        h.layoutSubtreeIfNeeded()
        windows.append(w)
        return h
    }

    private func draw<V: View>(_ view: V, _ size: CGSize?) throws -> NSBitmapImageRep {
        let h = host(view, size, .darkAqua)
        let rep = try XCTUnwrap(h.bitmapImageRepForCachingDisplay(in: h.bounds))
        h.cacheDisplay(in: h.bounds, to: rep)
        return rep
    }

    private func keep(_ h: NSView, _ name: String) throws {
        // SwiftUI applies a change of the model in the next turn of the run loop.
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        h.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(h.bitmapImageRepForCachingDisplay(in: h.bounds))
        h.cacheDisplay(in: h.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 2_000, name)
        guard let dir = ProcessInfo.processInfo.environment["ANNOTATE_SNAPSHOT_DIR"] else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }
}
