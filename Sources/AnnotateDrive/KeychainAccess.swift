import AnnotateCore
import Foundation

extension DriveSync {
    /// The sign-in state, without any Keychain dialog.
    public func syncReport() async throws -> ControlSyncReport {
        let jobs = try await engine.queue().jobs
        guard await auth.isSignedIn else { return ControlSyncReport(signedIn: false, keychain: .none, jobs: jobs) }
        do {
            let tokens = try await auth.tokens()
            return ControlSyncReport(signedIn: tokens != nil, account: tokens?.email, keychain: .ok, jobs: jobs)
        } catch let error as DriveError where error.kind == .keychain {
            return ControlSyncReport(signedIn: true, keychain: .needsAccess, jobs: jobs)
        }
    }

    /// Reads the sign-in with the system's Keychain dialog allowed, then runs
    /// the jobs that waited for it. `takeOwnership` makes this program the
    /// owner of the item: the signed app passes true, the CLI false.
    /// Blocks while the dialog is open, so call it off the main thread.
    public func unlockKeychain(takeOwnership: Bool) async throws -> Bool {
        let tokens: OAuthTokens?
        if takeOwnership {
            tokens = try await auth.unlock()
        } else {
            tokens = try await auth.unlockWithoutOwnership()
        }
        guard tokens != nil else { return false }
        try await engine.keychainUnlocked()
        return true
    }
}
