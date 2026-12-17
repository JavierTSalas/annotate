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
        for handler in AppHooks.launchHandlers { handler(model) }
        AppHooks.showOnboardingIfNeeded?()
    }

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
