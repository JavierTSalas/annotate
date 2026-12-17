import AnnotateCore
import AnnotateDrive
import AppKit

/// Answers the control socket. Each command calls the same code as the
/// hotkey, the bar or the mouse, so the CLI tests the real paths.
@MainActor
final class ControlHandler {
    let model: AppModel

    init(model: AppModel) {
        self.model = model
    }

    func handle(_ request: ControlRequest) async -> ControlResponse {
        let start = CACurrentMediaTime()
        if request.cmd == .sync {
            do {
                let report = try await sync(request.value ?? "status", path: request.path)
                let ms = (CACurrentMediaTime() - start) * 1000
                return ControlResponse(id: request.id, ok: true, sync: report, handledMs: ms)
            } catch let error as ControlError {
                return .failure(request.id, error.message)
            } catch {
                return .failure(request.id, "sync: \(error)")
            }
        }
        do {
            let bench = try await run(request)
            let ms = (CACurrentMediaTime() - start) * 1000
            return ControlResponse(id: request.id, ok: true, status: model.status(), bench: bench, handledMs: ms)
        } catch let error as ControlError {
            return .failure(request.id, error.message)
        } catch {
            return .failure(request.id, "\(error)")
        }
    }

    struct ControlError: Error {
        var message: String
    }

    private var controller: InkController { model.controller }

    private func displayID(_ index: Int?) throws -> CGDirectDisplayID {
        let screens = NSScreen.screens
        let i = index ?? 0
        guard screens.indices.contains(i) else {
            throw ControlError(message: "No display \(i). Displays: 0 to \(screens.count - 1).")
        }
        return screens[i].displayID
    }

    private func run(_ request: ControlRequest) async throws -> BenchReport? {
        switch request.cmd {
        case .status:
            break
        case .pen:
            let display = NSScreen.underPointer?.displayID
            switch request.value ?? "toggle" {
            case "on": controller.setPen(true, display: display)
            case "off": controller.setPen(false)
            case "toggle": controller.togglePen(display: display)
            case let other: throw ControlError(message: "pen takes on, off or toggle, not \(other)")
            }
        case .tool:
            guard let tool = request.value.flatMap(Tool.init(rawValue:)) else {
                throw ControlError(message: "tool takes pencil or eraser")
            }
            controller.setTool(tool, display: NSScreen.underPointer?.displayID)
        case .mode:
            guard let mode = request.value.flatMap(CanvasMode.init(rawValue:)) else {
                throw ControlError(message: "mode takes screen, whiteboard or playground")
            }
            controller.setMode(mode, display: NSScreen.underPointer?.displayID)
        case .undo:
            controller.undo()
        case .redo:
            controller.redo()
        case .clear:
            model.overlays.fadeForClear()
            controller.clearAll()
        case .draw:
            try await draw(request)
        case .hotkey:
            try await hotkey(request.value ?? "tap")
        case .record:
            try await record(request.value ?? "status")
        case .sync:
            break
        case .bench:
            return await BenchRunner(model: model).run(samples: max(5, min(request.samples ?? 30, 500)))
        }
        return nil
    }

    private func draw(_ request: ControlRequest) async throws {
        guard let strokes = request.strokes, !strokes.isEmpty, strokes.allSatisfy({ !$0.isEmpty }) else {
            throw ControlError(message: "draw needs at least one stroke with points")
        }
        let id = try displayID(request.display)
        guard let window = model.overlays.window(for: id) else {
            throw ControlError(message: "No overlay on display \(request.display ?? 0)")
        }
        if !controller.penOn { controller.setPen(true, display: id) }
        for stroke in strokes {
            await SyntheticMouse.stroke(stroke, in: window, intervalMs: max(0, request.intervalMs ?? 8))
        }
    }

    /// The app owns the Google sign-in, so the CLI syncs through it.
    private func sync(_ action: String, path: String?) async throws -> ControlSyncReport {
        let settings = SettingsStore.shared.settings
        guard let post = PostSession.shared, let drive = post.driveSync(for: settings) else {
            throw ControlError(message: "sync is off. Run: annotate sync config --mode google")
        }
        switch action {
        case "status":
            break
        case "unlock":
            await KeychainAccessPrompt.ask(sync: drive)
        case "now":
            if let path {
                guard let destination = drive.destination else { throw ControlError(message: "sync is off") }
                try await drive.engine.enqueue(folder: URL(fileURLWithPath: path, isDirectory: true),
                                               destination: destination)
            }
            await drive.engine.waitForDrain()
            try await drive.engine.recoverAfterLaunch()
            try await drive.engine.networkAvailable()
            if try await drive.syncReport().keychain == .ok { try await drive.engine.keychainUnlocked() }
            let jobs = try await Task.detached { try await drive.engine.drain() }.value
            if jobs.contains(where: { $0.state == .waitingForKeychain }) {
                await KeychainAccessPrompt.ask(sync: drive)
            }
        default:
            throw ControlError(message: "sync takes status, now or unlock")
        }
        return try await drive.syncReport()
    }

    /// The same calls as the Record button of the bar.
    private func record(_ action: String) async throws {
        let session = model.session
        switch action {
        case "start":
            guard !session.isRecording else { throw ControlError(message: "A recording is already running") }
            await session.startRecording()
            if !session.isRecording { throw ControlError(message: session.lastError ?? "The recording did not start") }
        case "stop":
            guard session.isRecording else { throw ControlError(message: "No recording is running") }
            await session.stopRecording(reason: "cli")
        case "status":
            break
        default:
            throw ControlError(message: "record takes start, stop or status")
        }
        model.bar.refresh()
        model.statusItem?.refresh()
    }

    private func hotkey(_ action: String) async throws {
        let screen = NSScreen.underPointer ?? NSScreen.main
        let point = screen.map { NSPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? .zero
        let driver = model.hotkeyDriver
        switch action {
        case "tap":
            driver.simulateKeyDown(at: point)
            driver.simulateKeyUp(at: point)
        case "hold":
            // Hold past the threshold, show the wheel, release in the center.
            driver.simulateKeyDown(at: point)
            try? await Task.sleep(for: .milliseconds(Int(driver.gesture.config.holdMs) + 120))
            driver.simulateKeyUp(at: point)
        default:
            throw ControlError(message: "hotkey takes tap or hold")
        }
    }
}
