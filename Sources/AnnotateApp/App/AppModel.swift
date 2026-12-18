import AnnotateCore
import AppKit
import QuartzCore

/// Builds the parts of the app and wires them together.
///
/// Everything exists from launch, so the hotkey only flips state: no window
/// is created on the hot path.
@MainActor
final class AppModel {
    let settings: AnnotateSettings
    let session: SessionHost
    let controller: InkController
    let overlays: OverlayManager
    let wheel: WheelWindow
    let hotkeys: HotkeyCenter
    let hotkeyDriver: HotkeyDriver
    let bar: FloatingBar
    let coach: PlaygroundCoach
    let screenWatcher: ScreenWatcher
    private(set) var statusItem: StatusItemController?
    private(set) var hotkeyRegistered = false

    /// - Parameter showsStatusItem: false in tests, which have no menu bar.
    init(settings: AnnotateSettings = (try? AnnotateSettings.load()) ?? AnnotateSettings(),
         sessionsRoot: URL? = nil, showsStatusItem: Bool = true) {
        self.settings = settings
        let config = settings.engineConfig()
        let root = sessionsRoot ?? (ProcessInfo.processInfo.environment["ANNOTATE_SESSIONS_ROOT"] != nil
                                    ? SessionHost.defaultRoot() : settings.sessionsRootURL)
        // The frame source needs the controller, which needs the session. Fill it in after.
        let session = SessionHost(root: root, frames: InkSnapshotFrameProvider { nil }, config: config)
        let controller = InkController(config: config, session: session)
        session.frames = InkSnapshotFrameProvider { [weak controller] in
            guard let controller else { return nil }
            let screen = NSScreen.screens.first { $0.displayID == controller.display } ?? NSScreen.main
            let size = screen?.frame.size ?? CGSize(width: 1440, height: 900)
            return controller.snapshot(size: size, scale: screen?.backingScaleFactor ?? 2)
        }
        self.session = session
        self.controller = controller
        controller.style = InkStyle(settings)
        overlays = OverlayManager(controller: controller)
        wheel = WheelWindow(layout: Theme.wheelLayout)
        hotkeys = HotkeyCenter()
        hotkeyDriver = HotkeyDriver(controller: controller, wheel: wheel, center: hotkeys)
        bar = FloatingBar(controller: controller, session: session, hotkeyDisplay: HotkeyCenter.defaultCombo.display)
        coach = PlaygroundCoach(controller: controller, hotkey: HotkeyCenter.defaultCombo.display)
        // Screen context follows the live setting, so turning it off stops it at once.
        screenWatcher = ScreenWatcher(session: session) { SettingsStore.shared.settings.recordScreenContext }
        session.screenAtFrame = { [weak screenWatcher] in await screenWatcher?.screenNow() }
        bar.onClearAll = { [weak overlays] in overlays?.fadeForClear() }
        if showsStatusItem {
            statusItem = StatusItemController(
                controller: controller, session: session, hotkeyDisplay: HotkeyCenter.defaultCombo.display,
                onOpenSessions: { [weak session] in
                    guard let session else { return }
                    if let open = AppHooks.openSessions { return open(session.root) }
                    try? FileManager.default.createDirectory(at: session.root, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(session.folder ?? session.root)
                },
                onQuit: { NSApp.terminate(nil) })
        }
        session.onChange = { [weak self] in
            self?.bar.refresh()
            self?.statusItem?.refresh()
            if let session = self?.session { RecordingStatus.shared.update(since: session.recordingSince, folder: session.folder) }
        }
    }

    /// Registers the hotkey. Call once the app has finished launching.
    func start() {
        prewarm()
        screenWatcher.start()
        hotkeyRegistered = hotkeyDriver.start(combo: .fromSettings(settings.hotkey))
        if !hotkeyRegistered {
            NSLog("Annotate: another app holds \(hotkeyDriver.comboDisplay). The menu bar item still works.")
        }
    }

    /// Loads what the first pen-on would load, so the first hotkey press is
    /// as fast as the next ones. Nothing shows on screen.
    private func prewarm() {
        // The pen cursor shows while the meeting app stays active.
        if !BackgroundCursor.enable() { NSLog("Annotate: the pen cursor cannot show while another app is active.") }
        let height = NSScreen.main?.frame.height ?? 900
        _ = PenCursor.cursor(tool: .pencil, eraserDiameter: 0)
        _ = PenCursor.cursor(tool: .eraser, eraserDiameter: controller.engine.config.eraserRadius * 2 * height)
        _ = MarkIcon.image(filled: true)
        _ = MarkIcon.image(filled: false)
        wheel.contentView?.layoutSubtreeIfNeeded()
        wheel.contentView?.displayIfNeeded()
        for window in overlays.windows.values { window.canvas.render() }
        CATransaction.flush()
    }

    /// Closes the open moment and the session. Call before quit.
    func shutDown() async {
        controller.finish()
        hotkeyDriver.stop()
        await session.end(reason: "quit")
    }

    // MARK: Status

    func status() -> ControlStatus {
        let screens = NSScreen.screens
        let displays = screens.enumerated().map { index, screen in
            ControlStatus.Display(index: index, id: screen.displayID, widthPt: Double(screen.frame.width),
                                  heightPt: Double(screen.frame.height), scale: Double(screen.backingScaleFactor),
                                  main: index == 0)
        }
        let overlayNumbers = screens.compactMap { overlays.window(for: $0.displayID)?.windowNumber }
        return ControlStatus(
            pen: controller.penOn, tool: controller.tool, mode: controller.mode,
            strokes: controller.strokes.count, canUndo: controller.canUndo, canRedo: controller.canRedo,
            expiresInMs: controller.expiresInMs, expiryMs: controller.engine.config.expiryMs,
            recording: session.isRecording, session: session.folder?.path, moments: session.momentCount,
            hotkey: hotkeyDriver.comboDisplay, hotkeyPresses: hotkeys.presses, hotkeyReleases: hotkeys.releases,
            displays: displays,
            windows: .init(overlays: overlayNumbers, bar: bar.number, wheel: wheel.number, coach: coach.number))
    }
}
