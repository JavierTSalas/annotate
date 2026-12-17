import AnnotateCore
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var model: AppModel?
    private var control: ControlServer?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel(settings: SettingsStore.shared.settings)
        self.model = model
        model.connectSettings()
        model.start()
        startControlSocket(model)
        installMainMenu(model)
        AppIconArt.applyIfUnbundled()
        for handler in AppHooks.launchHandlers { handler(model) }
        AppHooks.showOnboardingIfNeeded?()
    }

    /// The menu bar of the app and the Dock menu.
    private func installMainMenu(_ model: AppModel) {
        let menu = MainMenu.shared
        menu.sessionsRoot = { [weak model] in model?.session.root }
        menu.isRecording = { [weak model] in model?.session.isRecording ?? false }
        menu.toggleRecording = { [weak model] in
            guard let model else { return }
            Task {
                if model.session.isRecording { await model.session.stopRecording(reason: "menu") } else { await model.session.startRecording() }
                model.statusItem?.refresh()
            }
        }
        RecordingStatus.shared.toggle = menu.toggleRecording
        menu.install()
    }

    /// A click on the Dock icon shows the sessions on the desktop where the person is: a closed
    /// window opens, a minimized one comes back, one on another desktop comes to this one.
    ///
    /// `flag` cannot decide this. It is also true when the window is on another desktop, and
    /// when only the pen bar or the ink layer shows: then the click did nothing.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainMenu.shared.openSessions()
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { MainMenu.shared.dockMenu() }

    /// Annotate keeps running in the menu bar and the Dock when its last window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func startControlSocket(_ model: AppModel) {
        let handler = ControlHandler(model: model)
        let server = ControlServer { request in await handler.handle(request) }
        do {
            try server.start()
            control = server
        } catch {
            NSLog("Annotate: the control socket did not start: \(error)")
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // One log line names who asked: Annotate, the Dock, System Settings or another process.
        QuitSource.note()
        AppHooks.quitHandlers.forEach { $0() }
        guard let model, !quitting else { return .terminateNow }
        quitting = true
        // A recording must reach the disk, so its stop has no time limit.
        // With no recording, a stuck task must not keep the app alive: the
        // restart after a permission grant waits for this process to end.
        if !model.session.isRecording { Self.exitIfQuitHangs(after: 4) }
        control?.stop()
        Task {
            await model.shutDown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Ends the process from another thread, in case the main thread is stuck.
    private nonisolated static func exitIfQuitHangs(after seconds: Double) {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) {
            NSLog("Annotate: the quit did not finish in time. The app ends now.")
            exit(0)
        }
    }
}
