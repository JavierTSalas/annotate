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
        guard let model, !quitting else { return .terminateNow }
        quitting = true
        control?.stop()
        Task {
            await model.shutDown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
