import Foundation

/// Entry points that other workstreams fill in: onboarding and the settings
/// window. The menu shows an item only when its hook is set.
@MainActor
enum AppHooks {
    /// Opens the settings window.
    static var openSettings: (() -> Void)?
    /// Shows onboarding when it has not run yet. Called once at launch.
    static var showOnboardingIfNeeded: (() -> Void)?
}
