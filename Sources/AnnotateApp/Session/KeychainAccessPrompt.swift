import AnnotateCore
import AnnotateDrive
import AppKit

/// Annotate's Google sign-in on this Mac, as the pages show it.
enum GoogleSignInState: Equatable, Sendable {
    /// Annotate reads it without a question.
    case ok
    /// It is there, but macOS asks the person before Annotate can read it.
    case needsOK
    /// No sign-in on this Mac.
    case none

    /// The line that every page shows beside its Allow button.
    static let needsOKText = "Annotate needs your OK to read its Google sign-in"
}

/// Asks the person to let Annotate read its Google sign-in, with an
/// explanation first. The sync never shows the system's Keychain dialog by
/// itself; it waits in `waiting_for_keychain` until this runs.
@MainActor
enum KeychainAccessPrompt {
    /// What waits for the sign-in. It is the first sentence of the explanation.
    enum Reason {
        case upload, calendar

        var text: String {
            switch self {
            case .upload: return "Your session waits to upload to Google Drive."
            case .calendar: return "Annotate reads your meetings with its Google sign-in."
            }
        }
    }

    private static var asking = false

    /// The app's one sync. With sync off, the calendar still uses the sign-in: then one for the question alone.
    static func appSync() -> DriveSync {
        let settings = SettingsStore.shared.settings
        return PostSession.shared?.driveSync(for: settings) ?? DriveSync(settings: settings)
    }

    /// Shows the explanation, then the system dialog. On success, Annotate
    /// owns the Keychain item (no dialog next time) and the waiting jobs run.
    /// Call it only for a click of the person, or when their session waits to upload.
    @discardableResult
    static func ask(sync: DriveSync, reason: Reason = .upload) async -> Bool {
        guard !asking else { return false }
        asking = true
        defer { asking = false }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Allow Annotate to read its Google sign-in"
        alert.informativeText = """
            \(reason.text) Annotate keeps its Google sign-in \
            in your Keychain, and macOS asks you before Annotate can read it.

            Next, macOS asks for your login password. Choose Always Allow, so it does not ask again.
            """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        // The system dialog blocks the reading thread, so read off the main thread.
        let unlocked = await Task.detached(priority: .userInitiated) {
            (try? await sync.unlockKeychain(takeOwnership: true)) ?? false
        }.value
        guard unlocked else { return false }
        // With sync off, nothing uploads: the OK was for the calendar.
        if sync.destination != nil {
            Task.detached(priority: .utility) { _ = try? await sync.engine.drain() }
        }
        return true
    }
}
