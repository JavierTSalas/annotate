import AnnotateCore
import AppKit

/// The running app, as onboarding and settings see it.
///
/// `model` is nil in tests, which build the views without the app. Then every
/// call here does nothing, and the views fall back to local key events.
@MainActor
enum LiveApp {
    static var model: AppModel? { (NSApplication.shared.delegate as? AppDelegate)?.model }

    static var penOn: Bool { model?.controller.penOn ?? false }

    static func setPen(_ on: Bool) {
        guard let controller = model?.controller, controller.penOn != on else { return }
        controller.setPen(on)
    }

    /// Releases the global hotkey, so the next chord reaches a key recorder.
    static func pauseHotkey() { model?.hotkeyDriver.stop() }

    /// Registers the hotkey of the settings again. False when another app holds it.
    @discardableResult
    static func resumeHotkey() -> Bool {
        guard let model else { return true }
        return model.hotkeyDriver.start(combo: .fromSettings(SettingsStore.shared.settings.hotkey))
    }

    /// Calls `handler` with the pen state after each change. Nil without the app.
    static func observePen(_ handler: @escaping @MainActor (Bool) -> Void) -> UUID? {
        guard let controller = model?.controller else { return nil }
        return controller.observe { [weak controller] change in
            guard change == .pen, let controller else { return }
            handler(controller.penOn)
        }
    }
}

/// Keeps a window of ours clickable while the pen is live.
///
/// The ink overlay sits at screen-saver level and takes every click while the
/// pen is on. A tracked window moves one level above it for that time, and
/// back to the normal level after. Only the hotkey step of onboarding asks for it:
/// the person presses the hotkey there and must still reach its buttons
/// (`Onboarding.lift`). Every other window stays under the ink, and so does the
/// onboarding page on its other steps, so the pen writes over it.
@MainActor
enum WindowLift {
    private static let windows = NSHashTable<NSWindow>.weakObjects()
    private static var observer: UUID?

    static func track(_ window: NSWindow) {
        windows.add(window)
        if observer == nil { observer = LiveApp.observePen { _ in WindowLift.apply() } }
        apply()
    }

    /// Back to the normal level, and no longer lifted with the pen.
    static func untrack(_ window: NSWindow) {
        windows.remove(window)
        if window.level != .normal { window.level = .normal }
    }

    /// `penOn` is the state of the running app. A test passes its own.
    static func apply(penOn: Bool = LiveApp.penOn) {
        let level: NSWindow.Level = penOn ? Levels.bar : .normal
        for window in windows.allObjects where window.level != level { window.level = level }
    }
}
