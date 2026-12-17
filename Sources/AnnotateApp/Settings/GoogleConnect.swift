import AnnotateCore
import AnnotateDrive
import AppKit

/// Google sign-in for Drive sync, from the onboarding window and the Settings window.
///
/// It uses the client and the token store of `annotate sync login`, so the app
/// and the CLI share one sign-in. `MeetingCoordinator` and the calendar read the
/// same tokens.
@MainActor
enum GoogleConnect {
    struct Account: Equatable, Sendable {
        var email: String?

        /// "Connected as a@b.c." or "Connected."
        var summary: String { email.map { "Connected as \($0)." } ?? "Connected." }
    }

    enum Problem: Error, Equatable {
        case noClient
    }

    /// The Google client of this build. Tests replace it.
    static var client: @MainActor () -> OAuthClient? = { DriveSettings.load().oauthClient }
    /// Where the tokens live. Tests replace it.
    static var tokenStore: @MainActor () -> any TokenStoring = { TokenStores.standard() }
    /// Opens the consent page. Tests replace it.
    static var open: @Sendable (URL) -> Void = { url in
        Task { @MainActor in NSWorkspace.shared.open(url) }
    }

    /// True when this build can sign in to Google.
    static var isAvailable: Bool {
        SettingsWindow.connectGoogleDrive != nil || Self.client() != nil
    }

    /// The saved sign-in. Nil when the person is not signed in.
    static func account() async -> Account? {
        guard let oauth = Self.client() else { return nil }
        let auth = GoogleAuth(client: oauth, store: Self.tokenStore())
        guard let tokens = try? await auth.tokens() else { return nil }
        return Account(email: tokens.email)
    }

    /// Opens the Google consent page in the browser and waits for the answer.
    ///
    /// - Parameter calendar: also ask for the calendar, for meeting names and the record link.
    static func signIn(calendar: Bool) async throws -> Account {
        if let hook = SettingsWindow.connectGoogleDrive {
            return Account(email: try await hook())
        }
        guard let oauth = Self.client() else { throw Problem.noClient }
        let auth = GoogleAuth(client: oauth, store: Self.tokenStore())
        let scopes: [String] = calendar ? [GoogleOAuth.calendarScope] : []
        let tokens = try await auth.signIn(open: Self.open, extraScopes: scopes)
        return Account(email: tokens.email)
    }

    /// Removes the sign-in from this Mac, and revokes it at Google when possible.
    static func signOut() async {
        guard let oauth = Self.client() else { return }
        let auth = GoogleAuth(client: oauth, store: Self.tokenStore())
        try? await auth.signOut()
    }

    /// True when the meeting settings need the calendar.
    static func wantsCalendar(_ settings: AnnotateSettings) -> Bool {
        settings.meetingCalendarLookup || settings.meetingCalendarLink
    }
}

/// What the Drive step of onboarding offers.
enum DriveOption: Equatable {
    /// A Google sign-in exists on this Mac.
    case connected(email: String?)
    /// This build can sign in to Google.
    case signIn
    /// Google Drive for desktop is installed.
    case folder
    /// No Google sign-in and no Drive folder: sessions stay on this Mac.
    case localOnly

    static func choose(account: GoogleConnect.Account?, canSignIn: Bool, hasFolder: Bool) -> DriveOption {
        if let account { return .connected(email: account.email) }
        if canSignIn { return .signIn }
        return hasFolder ? .folder : .localOnly
    }
}
