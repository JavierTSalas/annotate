import AnnotateCore
import AppKit
import Carbon.HIToolbox

extension HotkeyCenter.Combo {
    /// The Carbon combo for a hotkey from the settings.
    init(_ chord: HotkeyChord) {
        var flags: UInt32 = 0
        if chord.modifiers.contains(.control) { flags |= UInt32(controlKey) }
        if chord.modifiers.contains(.option) { flags |= UInt32(optionKey) }
        if chord.modifiers.contains(.shift) { flags |= UInt32(shiftKey) }
        if chord.modifiers.contains(.command) { flags |= UInt32(cmdKey) }
        self.init(keyCode: UInt32(chord.macKeyCode), modifiers: flags, display: chord.displayString)
    }

    /// The combo from settings text. The default when the text does not parse.
    static func fromSettings(_ text: String) -> HotkeyCenter.Combo {
        guard let chord = try? HotkeyChord(parsing: text), (try? chord.validate()) != nil else {
            return HotkeyCenter.defaultCombo
        }
        return HotkeyCenter.Combo(chord)
    }
}

extension AppModel {
    /// Wires onboarding, the settings window and live settings changes.
    func connectSettings() {
        AppAppearance.apply(SettingsStore.shared.settings.appearance)
        AppHooks.openSettings = { SettingsWindow.show() }
        AppHooks.showOnboardingIfNeeded = { Onboarding.showIfNeeded() }
        AppHooks.quitHandlers.append { Onboarding.appWillQuit() }
        AppHooks.openSessions = { SessionsWindow.show(root: $0) }
        // A recording that cannot start for a missing permission shows how to allow it.
        session.onRecordingRefused = { _ in
            SessionsWindow.restoreAfterRecording()
            CuePlayer.shared.play(.error)
            _ = PermissionCenter.shared.recordingWasRefused()
        }
        SessionsWindow.isBusy = { [weak self] in self.map { $0.controller.penOn || $0.session.isRecording } ?? false }
        let root = session.root
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            SessionsWindow.prewarm(root: root)
        }
        SettingsStore.shared.observe { [weak self] old, new in
            self?.apply(old: old, new: new)
        }
    }

    /// One change of the settings, applied to the running app.
    func apply(old: AnnotateSettings, new: AnnotateSettings) {
        if old.expirySeconds != new.expirySeconds {
            controller.setExpiry(ms: Int64(max(0, new.expirySeconds)) * 1000)
        }
        if old.hotkey != new.hotkey {
            hotkeyDriver.stop()
            if !hotkeyDriver.start(combo: .fromSettings(new.hotkey)) {
                NSLog("Annotate: another app holds \(new.hotkey).")
            }
        }
        if old.appearance != new.appearance { AppAppearance.apply(new.appearance) }
        // The color and the width of General apply at once, also to the ink that is on screen.
        if old.inkColor != new.inkColor || old.inkWidth != new.inkWidth { controller.style = InkStyle(new) }
        statusItem?.refresh()
    }
}
