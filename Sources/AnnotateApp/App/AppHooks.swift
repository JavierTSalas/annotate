import Foundation

/// Entry points that other workstreams fill in: onboarding and the settings
/// window. The menu shows an item only when its hook is set.
@MainActor
enum AppHooks {
    /// Opens the settings window.
    static var openSettings: (() -> Void)?
    /// Shows onboarding when it has not run yet. Called once at launch.
    static var showOnboardingIfNeeded: (() -> Void)?
    /// Opens the Sessions window for this sessions root. Nil opens Finder.
    static var openSessions: ((URL) -> Void)?
    /// Runs after launch with the wired app, for example to start the meeting
    /// monitor. Each workstream appends its own starter.
    static var launchHandlers: [(AppModel) -> Void] = []
    /// Runs when the app is asked to quit, before its windows close.
    static var quitHandlers: [() -> Void] = []
}
