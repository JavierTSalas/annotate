import AnnotateCore
import AnnotateDrive
import AppKit
import SwiftUI
import XCTest
@testable import AnnotateApp

/// Renders each onboarding step and each Settings pane offscreen.
///
/// Set `ANNOTATE_SNAPSHOT_DIR` to keep the PNGs. Onboarding is a page of the main window:
/// the test checks that each step lays out at the smallest window (820 × 560) and at the
/// default one, with its buttons in view. It also measures the time of a step change.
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
            let png = try render(OnboardingView(model: model), size: Self.design)
            try keep(png, name: "onboarding-\(step.number)-\(step.rawValue).png")
            let light = try render(OnboardingView(model: model), size: Self.design, appearance: .aqua)
            try keep(light, name: "onboarding-\(step.number)-\(step.rawValue)-light.png")
            let wide = try render(OnboardingView(model: model), size: Self.wide, appearance: .aqua)
            try keep(wide, name: "onboarding-\(step.number)-\(step.rawValue)-wide-light.png")
            try keep(render(OnboardingView(model: model), size: Self.wide), name: "onboarding-\(step.number)-\(step.rawValue)-wide.png")
        }
    }

    /// In the smallest window the buttons of a step stay in view: its coral button is drawn
    /// in the bottom right corner, above the margin.
    func testTheButtonsStayInViewInTheSmallestWindow() throws {
        for step in [OnboardingStep.draw, .systemAudio, .meetTip, .agent] {
            var flow = OnboardingFlow(start: step)
            flow.hasDrawn = true
            let png = try render(OnboardingView(model: OnboardingModel(flow: flow)), size: Self.design, appearance: .aqua)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
            let sx = CGFloat(rep.pixelsWide) / Self.design.width, sy = CGFloat(rep.pixelsHigh) / Self.design.height
            var coral = 0
            for y in stride(from: 496, through: 528, by: 4) {
                for x in stride(from: 560, through: 778, by: 3) {
                    guard let c = rep.colorAt(x: Int(CGFloat(x) * sx), y: Int(CGFloat(y) * sy))?.usingColorSpace(.sRGB) else { continue }
                    if c.redComponent > 0.6, c.redComponent - c.blueComponent > 0.35 { coral += 1 }
                }
            }
            XCTAssertGreaterThan(coral, 20, "\(step.rawValue): no button in the bottom right corner")
        }
    }

    /// Onboarding is a page of the main window, with no window of its own. The sidebar and
    /// the pages wait under it, hidden, and the window's keys leave it alone. The page comes
    /// and goes within the interaction budget, and its end starts the ink tour.
    func testOnboardingIsAPageOfTheMainWindow() async throws {
        let root = settingsFile.deletingLastPathComponent().appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var main = SessionsWindow(root: root, syncQueueURL: nil, live: false)
        var window = try XCTUnwrap(main.window)
        var host = try XCTUnwrap(window.contentView)
        var windowsBefore = NSApp.windows.count
        for (name, size) in [("small", Self.design), ("wide", Self.wide)] {
            if name == "wide" {
                // A window of its own: the page of the small one is still on its way out.
                XCTAssertEqual(NSApp.windows.count, windowsBefore, "onboarding opens no window")
                main = SessionsWindow(root: root, syncQueueURL: nil, live: false)
                window = try XCTUnwrap(main.window)
                host = try XCTUnwrap(window.contentView)
                windowsBefore = NSApp.windows.count
            }
            // The tour draws its end at once: no wait in a test.
            main.state.inkTourMoves = false
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            host.display()
            let model = OnboardingModel(flow: OnboardingFlow(start: .systemAudio))
            var start = Date()
            Onboarding.attach(model, to: main.state)
            host.layoutSubtreeIfNeeded()
            host.display()
            var ms = Date().timeIntervalSince(start) * 1000
            XCTAssertLessThan(ms, 200, "showing onboarding took \(Int(ms)) ms")
            print(String(format: "Interaction onboarding show, %@ window: %.1f ms", name, ms))
            XCTAssertTrue(main.state.onboarding === model)
            XCTAssertNil(main.state.guide)
            XCTAssertFalse(main.handle(Self.key(53, "\u{1B}")), "Esc belongs to onboarding")
            XCTAssertFalse(main.handle(Self.key(40, "k", [.command])), "no search over onboarding")
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: appearance)
                try keep(snapshot(host), name: "window-onboarding-\(name)-\(look).png")
            }
            start = Date()
            Onboarding.detach(from: main.state)
            host.layoutSubtreeIfNeeded()
            host.display()
            ms = Date().timeIntervalSince(start) * 1000
            XCTAssertLessThan(ms, 200, "the way to the library took \(Int(ms)) ms")
            print(String(format: "Interaction onboarding hide, %@ window: %.1f ms", name, ms))
            XCTAssertNil(main.state.onboarding)
            XCTAssertEqual(main.state.page, .library)
            XCTAssertTrue(main.state.inkTour)
        }
        XCTAssertEqual(NSApp.windows.count, windowsBefore, "onboarding opens no window")
        // The tour brings the sidebar in, then the pen writes its notes. Here its end shows at once.
        for _ in 0..<20 where !main.state.tourSidebarIn { try await Task.sleep(for: .milliseconds(10)) }
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(main.state.tourSidebarIn)
        XCTAssertTrue(main.state.showSidebar)
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            try keep(snapshot(host), name: "window-ink-tour-\(look).png")
        }
    }

    /// Onboarding follows the appearance: dark text on a light surface in light mode, the
    /// reverse in dark mode, at 4.5:1 or more for every text color on every surface.
    func testOnboardingColorsFollowTheAppearance() throws {
        let surfaces = [BrandTokens.surface, BrandTokens.raised, BrandTokens.ground]
        let texts = [BrandTokens.text, BrandTokens.textSecondary, BrandTokens.textTertiary, BrandTokens.coralText]
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: look))
            for surface in surfaces {
                for text in texts {
                    let ratio = Self.contrast(text, on: surface, in: appearance)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(look.rawValue): \(text) on \(surface) is \(ratio):1")
                }
            }
            let window = Self.luminance(NSColor(BrandTokens.surface), in: appearance)
            XCTAssertEqual(Self.luminance(Onboarding.background, in: appearance), window, accuracy: 0.01)
            XCTAssertEqual(window > 0.5, look == .aqua, "the window is light only in light mode")
        }
    }

    /// The title of a step is the text color, also when the step is drawn alone in light mode.
    func testAStepDrawnAloneInLightModeIsNotBlackOnBlack() throws {
        let model = OnboardingModel(flow: OnboardingFlow(start: .searchable))
        let view = SearchableStep(model: model, choice: .codex, found: [.codex]).modifier(OnboardingFrame())
        let png = try render(view, size: Self.design, appearance: .aqua)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
        // A point of the margin, left of the picture: the window surface.
        let margin = try XCTUnwrap(rep.colorAt(x: 8 * rep.pixelsWide / Int(Self.design.width), y: 300 * rep.pixelsHigh / Int(Self.design.height)))
        XCTAssertGreaterThan(margin.usingColorSpace(.sRGB)?.brightnessComponent ?? 0, 0.9)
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

    /// "Make it searchable": on this Mac by default, then a provider that leaves the Mac shows its
    /// facts beside its button. Rendering sends nothing and changes no setting.
    func testSearchableStepShowsTheFactsBeforeAnythingIsSent() throws {
        let model = OnboardingModel(flow: OnboardingFlow(start: .searchable))
        let before = model.store.settings
        let number = OnboardingStep.searchable.number
        for (name, choice) in [("device", nil), ("codex", AIProviderID.codex), ("openrouter", .openRouter)] as [(String, AIProviderID?)] {
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let view = SearchableStep(model: model, choice: choice, found: [.claudeCode, .codex]).modifier(OnboardingFrame())
                try keep(render(view, size: Self.design, appearance: appearance), name: "onboarding-\(number)-searchable-\(name)-\(look).png")
            }
        }
        XCTAssertEqual(model.store.settings, before)
        XCTAssertTrue(SearchableCopy.note(nil, found: true).contains("Nothing leaves"))
        let warning = SearchableCopy.note(.codex, found: true)
        XCTAssertTrue(warning.hasPrefix("This sends text off your Mac"))
        XCTAssertTrue(warning.contains("OpenAI through Codex"))
        XCTAssertTrue(warning.contains("Never audio, video or screenshots"))
        XCTAssertTrue(SearchableCopy.note(.claudeCode, found: true).contains("Anthropic through Claude Code"))
        XCTAssertEqual(SearchableCopy.button(.codex), "Send to Codex and Turn On")
    }

    /// The choice in the step is one tap: well under the 200 ms budget.
    func testAPickInTheSearchableStepIsFast() throws {
        let model = OnboardingModel(flow: OnboardingFlow(start: .searchable))
        let host = NSHostingView(rootView: SearchableStep(model: model, choice: .codex, found: [.codex]))
        host.frame = NSRect(origin: .zero, size: Self.design)
        host.layoutSubtreeIfNeeded()
        let start = Date()
        host.rootView = SearchableStep(model: model, choice: .claudeCode, found: [.codex])
        host.layoutSubtreeIfNeeded()
        host.display()
        let ms = Date().timeIntervalSince(start) * 1000
        XCTAssertLessThan(ms, 200, "a pick took \(Int(ms)) ms")
    }

    func testAStepChangeIsFast() throws {
        let model = OnboardingModel(flow: OnboardingFlow(start: .hotkey))
        let host = NSHostingView(rootView: OnboardingView(model: model))
        host.frame = NSRect(origin: .zero, size: Self.design)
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

    // MARK: Screen Recording step

    func testRestartingShowsOnlyWhenTheRestartRuns() {
        // The state alone must not say "Restarting…": the person waited 5 minutes on that label.
        XCTAssertEqual(ScreenRecordingCopy.status(.needsRestart, restarting: false, asked: true),
                       "Access found. Restart Annotate to use it.")
        XCTAssertEqual(ScreenRecordingCopy.status(.needsRestart, restarting: true, asked: true),
                       "Access found. Restarting…")
        XCTAssertEqual(ScreenRecordingCopy.status(.granted, restarting: false, asked: false), "Access found.")
        XCTAssertTrue(ScreenRecordingCopy.status(.denied, restarting: false, asked: true).contains("top list"))
        let model = OnboardingModel(flow: OnboardingFlow(start: .screenRecording))
        XCTAssertFalse(model.restarting)
        XCTAssertFalse(model.restartIsSlow)
    }

    func testARestartStartsTheBundleOrTheBareProgram() {
        XCTAssertEqual(PermissionCenter.startCommand(for: URL(fileURLWithPath: "/Applications/Annotate.app")),
                       "/usr/bin/open -n '/Applications/Annotate.app'")
        let bare = PermissionCenter.startCommand(for: URL(fileURLWithPath: "/tmp/build/debug"),
                                                 executable: URL(fileURLWithPath: "/tmp/build/debug/AnnotateApp"))
        XCTAssertEqual(bare, "'/tmp/build/debug/AnnotateApp' >/dev/null 2>&1 &")
        XCTAssertNil(PermissionCenter.startCommand(for: URL(fileURLWithPath: "/tmp/build/debug"), executable: nil))
    }

    func testTheQuitLogNamesTheSender() {
        XCTAssertEqual(QuitSource.describe(pid: 7, own: 7) { _ in nil }, "Annotate itself, by an Apple event")
        XCTAssertEqual(QuitSource.describe(pid: 9, own: 7) { _ in nil }, "a process with no app, pid 9")
        // No Apple event runs in a test: the quit comes from Annotate.
        XCTAssertTrue(QuitSource.current.hasPrefix("Annotate itself"))
    }

    func testANewWindowIsHeldInFrontForItsFirstSeconds() {
        XCTAssertEqual(FrontHold.checks, FrontHold.checks.sorted())
        XCTAssertLessThanOrEqual(FrontHold.checks.last ?? 0, 3, "The window must go back to its level after 3 s")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: true)
        // A window that is not on the screen is not in front.
        XCTAssertFalse(FrontHold.isInFront(window))
    }

    // MARK: Permission guide

    func testAppInstallerRules() throws {
        let home = URL(fileURLWithPath: "/Users/someone")
        XCTAssertTrue(AppInstaller.isInApplications(URL(fileURLWithPath: "/Applications/Annotate.app"), home: home))
        XCTAssertTrue(AppInstaller.isInApplications(URL(fileURLWithPath: "/Users/someone/Applications/Annotate.app"), home: home))
        XCTAssertFalse(AppInstaller.isInApplications(URL(fileURLWithPath: "/Users/someone/Projects/annotate/dist/Annotate.app"),
                                                     home: home))
        XCTAssertFalse(AppInstaller.isInApplications(URL(fileURLWithPath: "/Applications-old/Annotate.app"), home: home))
        // The test runner is not an app bundle, so no install is offered here.
        XCTAssertFalse(AppInstaller.canOffer)

        // The copy is whole. A second copy replaces the first one.
        let dir = settingsFile.deletingLastPathComponent()
        let source = dir.appendingPathComponent("dist/Annotate.app")
        let target = dir.appendingPathComponent("Applications/Annotate.app")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let marker = source.appendingPathComponent("Contents/version.txt")
        try Data("1".utf8).write(to: marker)
        try AppInstaller.copy(source, to: target)
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("Contents/version.txt"), encoding: .utf8), "1")
        try Data("2".utf8).write(to: marker)
        try AppInstaller.copy(source, to: target)
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("Contents/version.txt"), encoding: .utf8), "2")
    }

    func testCopyPathPutsTheFullPathOnThePasteboard() {
        let board = NSPasteboard(name: NSPasteboard.Name("annotate.test.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let path = "/Users/someone/Projects/annotate/.claude/worktrees/capture/dist/Annotate.app"
        AppLocatorCopy.copy(path, to: board)
        XCTAssertEqual(board.string(forType: .string), path)
    }

    func testGuideStepsNameTheList() {
        let screen = PermissionGuideModel(target: .system(.screenRecording), onGranted: nil)
        XCTAssertEqual(screen.steps.count, 3)
        XCTAssertTrue(screen.steps[1].contains("top list"))
        XCTAssertTrue(screen.steps[2].contains("Copy Path"))
        let audio = PermissionGuideModel(target: .system(.systemAudio), onGranted: nil)
        XCTAssertEqual(audio.steps.count, 4)
        XCTAssertTrue(audio.steps[1].contains("top list"))
        XCTAssertEqual(audio.waitingText, "Listening for a sound…")
    }

    /// Renders the card of the guide panel with a long path. The path wraps; it is not cut.
    func testAppLocatorCardRenders() throws {
        let app = URL(fileURLWithPath: "/Users/someone/Projects/annotate/.claude/worktrees/capture/dist/Annotate.app")
        let card = AppLocatorCard(url: app, offersInstall: true)
            .padding(20)
            .frame(width: 340)
            .foregroundStyle(BrandTokens.text)
            .background(BrandTokens.surface)
        try keep(render(card, size: nil), name: "guide-app-card.png")
        let guide = PermissionGuideView(model: PermissionGuideModel(target: .system(.screenRecording), onGranted: nil))
        try keep(render(guide, size: nil), name: "guide-screen-recording.png")
        let audio = PermissionGuideView(model: PermissionGuideModel(target: .system(.systemAudio), onGranted: nil))
        try keep(render(audio, size: nil), name: "guide-system-audio.png")
    }

    // MARK: System audio step

    func testSystemAudioStateRules() {
        // Silence proves nothing: a tap without access gives exact zeros.
        XCTAssertEqual(SystemAudioState.listening.after(level: 0), .listening)
        XCTAssertEqual(SystemAudioState.listening.after(level: 0.0005), .listening)
        XCTAssertEqual(SystemAudioState.listening.after(level: 0.2), .heard)
        // Only a running check can hear. A heard sound stays known.
        XCTAssertEqual(SystemAudioState.unknown.after(level: 0.9), .unknown)
        XCTAssertEqual(SystemAudioState.failed.after(level: 0.9), .failed)
        XCTAssertEqual(SystemAudioState.heard.after(level: 0), .heard)
        XCTAssertEqual(PermissionCenter.displayLevel(0), 0)
        XCTAssertEqual(PermissionCenter.displayLevel(1), 1)
        XCTAssertEqual(PermissionCenter.displayLevel(0.1), 0.6, accuracy: 0.001)
        let states: [SystemAudioState] = [.unknown, .listening, .heard, .failed]
        for state in states {
            XCTAssertFalse(SystemAudioCopy.text(state).isEmpty)
            XCTAssertFalse(state.label.isEmpty)
        }
    }

    /// Renders the step while it listens and after it heard the Mac. No tap opens in a test.
    func testSystemAudioStepRendersEachState() throws {
        let center = PermissionCenter.shared
        defer { center.showSystemAudio(.unknown) }
        let model = OnboardingModel(flow: OnboardingFlow(start: .systemAudio))
        XCTAssertFalse(center.isCheckingSystemAudio)
        let number = OnboardingStep.systemAudio.number

        // The hint is quiet at first. After 10 s without a sound it names System Settings.
        for (name, look) in [("", NSAppearance.Name.darkAqua), ("-light", .aqua)] {
            center.showSystemAudio(.listening, level: 0, listeningSince: Date())
            try keep(render(OnboardingView(model: model), size: Self.design, appearance: look), name: "onboarding-\(number)-system_audio-listening\(name).png")
            center.showSystemAudio(.listening, level: 0, listeningSince: Date().addingTimeInterval(-12))
            try keep(render(OnboardingView(model: model), size: Self.design, appearance: look), name: "onboarding-\(number)-system_audio-silent\(name).png")
        }

        center.showSystemAudio(.heard, level: 0.7)
        XCTAssertEqual(center.status(.systemAudio), .granted)
        XCTAssertTrue(center.facts.systemAudioReady)
        try keep(render(OnboardingView(model: model), size: Self.design), name: "onboarding-\(number)-system_audio-heard.png")
        let pane = try render(SettingsPaneView(pane: .permissions, store: SettingsStore.shared), size: nil, appearance: .aqua)
        try keep(pane, name: "settings-permissions-audio-heard.png")

        // "Not now" and Next never wait for the proof.
        center.showSystemAudio(.unknown)
        model.next()
        XCTAssertEqual(model.step, .speech)
    }

    func testSystemAudioIsPassedOverWhenRecordingItIsOff() {
        let store = SettingsStore.shared
        defer { store.update { $0.recordSystemAudio = true } }
        store.update { $0.recordSystemAudio = false }
        XCTAssertTrue(PermissionCenter.shared.facts.systemAudioReady)
        store.update { $0.recordSystemAudio = true }
        XCTAssertFalse(PermissionCenter.shared.facts.systemAudioReady)
    }

    // MARK: Drive step

    func testDriveOptionRules() {
        let account = GoogleConnect.Account(email: "you@example.com")
        XCTAssertEqual(DriveOption.choose(account: account, canSignIn: true, hasFolder: true),
                       .connected(email: "you@example.com"))
        XCTAssertEqual(DriveOption.choose(account: nil, canSignIn: true, hasFolder: true), .signIn)
        XCTAssertEqual(DriveOption.choose(account: nil, canSignIn: false, hasFolder: true), .folder)
        XCTAssertEqual(DriveOption.choose(account: nil, canSignIn: false, hasFolder: false), .localOnly)
        // No state has an empty title, text or button.
        let options: [DriveOption] = [.connected(email: nil), .signIn, .folder, .localOnly]
        for option in options {
            XCTAssertFalse(DriveCopy.title(option).isEmpty)
            XCTAssertFalse(DriveCopy.text(option, calendar: true).isEmpty)
            XCTAssertFalse(DriveCopy.primary(option, connecting: false, syncIsOn: false).isEmpty)
        }
    }

    /// Renders the Drive step for each thing a Mac can have, and presses the primary button.
    func testDriveStepRendersEachOption() async throws {
        let dir = settingsFile.deletingLastPathComponent()
        let cloud = dir.appendingPathComponent("CloudStorage")
        let tokenFile = dir.appendingPathComponent("tokens.json")
        let liveCloud = DriveFolderLocator.cloudStorage
        let liveClient = GoogleConnect.client
        let liveTokens = GoogleConnect.tokenStore
        defer {
            DriveFolderLocator.cloudStorage = liveCloud
            GoogleConnect.client = liveClient
            GoogleConnect.tokenStore = liveTokens
            SettingsStore.shared.update { $0.syncMode = .off }
        }
        DriveFolderLocator.cloudStorage = cloud
        GoogleConnect.client = { nil }
        GoogleConnect.tokenStore = { FileTokenStore(url: tokenFile) }
        SettingsStore.shared.update { $0.syncMode = .off }

        // 1. No Google client and no Drive app: one button, and it moves on.
        var model = OnboardingModel(flow: OnboardingFlow(start: .drive))
        XCTAssertEqual(model.driveOption, .localOnly)
        try keep(render(OnboardingView(model: model), size: Self.design), name: "onboarding-\(OnboardingStep.drive.number)-drive-local.png")
        model.connectDrive()
        XCTAssertEqual(model.step, .searchable)
        XCTAssertEqual(model.store.settings.syncMode, .off)

        // 2. Google Drive for desktop is installed.
        try FileManager.default.createDirectory(
            at: cloud.appendingPathComponent("GoogleDrive-you@example.com/My Drive"), withIntermediateDirectories: true)
        model = OnboardingModel(flow: OnboardingFlow(start: .drive))
        XCTAssertEqual(model.driveOption, .folder)
        try keep(render(OnboardingView(model: model), size: Self.design), name: "onboarding-\(OnboardingStep.drive.number)-drive-folder.png")
        model.connectDrive()
        XCTAssertEqual(model.store.settings.syncMode, .driveFolder)
        SettingsStore.shared.update { $0.syncMode = .off }

        // 3. This build can sign in to Google. Sign-in wins over the folder.
        GoogleConnect.client = { OAuthClient(id: "test-client") }
        model = OnboardingModel(flow: OnboardingFlow(start: .drive))
        await model.reloadDriveAccount()
        XCTAssertEqual(model.driveOption, .signIn)
        try keep(render(OnboardingView(model: model), size: Self.design), name: "onboarding-\(OnboardingStep.drive.number)-drive-sign-in.png")

        // 4. A sign-in exists on this Mac, for example from `annotate sync login`.
        try FileTokenStore(url: tokenFile).save(OAuthTokens(accessToken: "a", refreshToken: "r", expiresAt: .now(),
                                                            email: "you@example.com"))
        await model.reloadDriveAccount()
        XCTAssertEqual(model.driveOption, .connected(email: "you@example.com"))
        try keep(render(OnboardingView(model: model), size: Self.design), name: "onboarding-\(OnboardingStep.drive.number)-drive-connected.png")
        model.connectDrive()
        XCTAssertEqual(model.step, .searchable)
        XCTAssertEqual(model.store.settings.syncMode, .googleSignIn)
    }

    func testGoogleSignInTurnsSyncOnAndMovesOn() async throws {
        let liveClient = GoogleConnect.client
        defer {
            GoogleConnect.client = liveClient
            SettingsWindow.connectGoogleDrive = nil
            SettingsStore.shared.update { $0.syncMode = .off }
        }
        GoogleConnect.client = { nil }
        SettingsWindow.connectGoogleDrive = { "you@example.com" }
        SettingsStore.shared.update { $0.syncMode = .off }
        let model = OnboardingModel(flow: OnboardingFlow(start: .drive))
        XCTAssertEqual(model.driveOption, .signIn)
        model.connectDrive()
        XCTAssertTrue(model.connectingDrive)
        XCTAssertNotNil(model.driveStatus)
        for _ in 0..<100 where model.step == .drive { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(model.step, .searchable)
        XCTAssertFalse(model.connectingDrive)
        XCTAssertEqual(model.driveAccount, GoogleConnect.Account(email: "you@example.com"))
        XCTAssertEqual(model.store.settings.syncMode, .googleSignIn)
    }

    func testNotNowLeavesSyncOff() {
        let liveClient = GoogleConnect.client
        defer { GoogleConnect.client = liveClient }
        GoogleConnect.client = { OAuthClient(id: "test-client") }
        SettingsStore.shared.update { $0.syncMode = .off }
        let model = OnboardingModel(flow: OnboardingFlow(start: .drive))
        model.skipDrive()
        XCTAssertEqual(model.step, .searchable)
        XCTAssertEqual(model.store.settings.syncMode, .off)
    }

    // MARK: Notices step

    /// Renders the step and presses Turn On. In a test, macOS is not asked and no sound plays.
    func testTheNoticesStepAsksNothingAndPlaysNothingInATest() async throws {
        XCTAssertNotNil(CuePlayer.shared.silencedBecause, "a test must never play a sound")
        XCTAssertEqual(NoticeCenter.shared.permission, .unavailable)
        XCTAssertFalse(NoticeCenter.shared.isAnswered)
        let model = OnboardingModel(flow: OnboardingFlow(start: .notices))
        XCTAssertEqual(model.step, .notices)
        try keep(render(OnboardingView(model: model), size: Self.design),
                 name: "onboarding-\(OnboardingStep.notices.number)-notices.png")
        try keep(render(OnboardingView(model: model), size: Self.design, appearance: .aqua),
                 name: "onboarding-\(OnboardingStep.notices.number)-notices-light.png")
        NoticesButtons.turnOn(model)
        for _ in 0..<40 where model.step == .notices { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(model.step, .meetTip)
    }

    func testTheNoticesPaneRendersInLightAndDark() throws {
        let view = SettingsPaneView(pane: .notices, store: SettingsStore.shared)
        try keep(render(view, size: nil, appearance: .aqua), name: "settings-notices-light.png")
        try keep(render(view, size: nil, appearance: .darkAqua), name: "settings-notices-dark.png")
    }

    // MARK: Helpers

    /// The smallest main window, where onboarding must still fit.
    private static let design = CGSize(width: 820, height: 560)
    /// The main window at its first size.
    private static let wide = CGSize(width: 1320, height: 820)

    private static func key(_ code: UInt16, _ chars: String, _ mods: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0, context: nil,
                         characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    }

    /// The view as the window draws it.
    private func snapshot(_ view: NSView) throws -> Data {
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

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

    /// The WCAG contrast ratio of two colors, as an appearance resolves them.
    private static func contrast(_ a: Color, on b: Color, in appearance: NSAppearance) -> Double {
        let l1 = luminance(NSColor(a), in: appearance), l2 = luminance(NSColor(b), in: appearance)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private static func luminance(_ color: NSColor, in appearance: NSAppearance) -> Double {
        var rgb: [Double] = [0, 0, 0]
        appearance.performAsCurrentDrawingAppearance {
            guard let c = color.usingColorSpace(.sRGB) else { return }
            rgb = [Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)]
        }
        let linear = rgb.map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    private func keep(_ png: Data, name: String) throws {
        XCTAssertGreaterThan(png.count, 2_000, name)
        guard let dir = ProcessInfo.processInfo.environment["ANNOTATE_SNAPSHOT_DIR"] else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url)
    }
}
