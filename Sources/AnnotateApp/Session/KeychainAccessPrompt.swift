import AnnotateCore
import AnnotateDrive
import AppKit

/// Asks the person to let Annotate read its Google sign-in, with an
/// explanation first. The sync never shows the system's Keychain dialog by
/// itself; it waits in `waiting_for_keychain` until this runs.
@MainActor
enum KeychainAccessPrompt {
    private static var asking = false

    /// Shows the explanation, then the system dialog. On success, Annotate
    /// owns the Keychain item (no dialog next time) and the waiting jobs run.
    @discardableResult
    static func ask(sync: DriveSync) async -> Bool {
        guard !asking else { return false }
        asking = true
        defer { asking = false }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Allow Annotate to read its Google sign-in"
        alert.informativeText = """
            Your session waits to upload to Google Drive. Annotate keeps its Google sign-in \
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
        Task.detached(priority: .utility) { _ = try? await sync.engine.drain() }
        return true
    }
}
