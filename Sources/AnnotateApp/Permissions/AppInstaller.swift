import AppKit
import Foundation

/// Copies Annotate.app into Applications and starts it from there.
///
/// The "+" button of a list in System Settings opens a file window at
/// Applications. An app that runs from another folder is not in it. After the
/// copy, Annotate is where macOS and the person look for apps.
@MainActor
enum AppInstaller {
    static let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)

    /// True when `url` is in Applications, or in the Applications folder of the person.
    nonisolated static func isInApplications(_ url: URL,
                                             home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let path: String = url.standardizedFileURL.path
        let own: String = home.appendingPathComponent("Applications").path
        return path.hasPrefix("/Applications/") || path.hasPrefix(own + "/")
    }

    /// True when this copy runs from Applications.
    static var isInstalled: Bool { isInApplications(Bundle.main.bundleURL) }

    /// True when the guide can offer the copy: an app bundle that is not in Applications.
    static var canOffer: Bool { AppLocation.isBundled && !isInstalled }

    /// Where the copy goes.
    static var destination: URL {
        applications.appendingPathComponent(Bundle.main.bundleURL.lastPathComponent, isDirectory: true)
    }

    /// Copies `source` to `destination`. An older copy at `destination` goes to the Trash.
    nonisolated static func copy(_ source: URL, to destination: URL) throws {
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) {
            // The Trash keeps the older copy. A volume with no Trash removes it.
            do { try files.trashItem(at: destination, resultingItemURL: nil) } catch { try files.removeItem(at: destination) }
        }
        try files.copyItem(at: source, to: destination)
    }

    /// Copies this app into Applications, then quits and starts the copy.
    /// Onboarding resumes at its step after the restart.
    static func installAndRelaunch() throws {
        let target = destination
        try copy(Bundle.main.bundleURL, to: target)
        Onboarding.prepareForRestart()
        PermissionCenter.shared.relaunch(from: target)
    }
}
