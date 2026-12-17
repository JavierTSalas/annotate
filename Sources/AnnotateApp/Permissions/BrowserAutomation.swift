import AnnotateCore
import AppKit
import CoreServices
import Observation
import os

/// The Automation permission for each browser. With it, a moment saves the page URL.
///
/// macOS asks once for each browser, and only while that browser runs.
/// The app name and the window title need no Automation permission.
@MainActor @Observable
final class BrowserAutomation {
    static let shared = BrowserAutomation()

    struct Browser: Identifiable, Equatable, Sendable {
        var bundleID: String
        var name: String
        var id: String { bundleID }
    }

    enum Status: Equatable, Sendable {
        case granted
        case notAsked
        case denied
        /// Installed, not running. macOS can ask only while it runs.
        case notRunning

        var label: String {
            switch self {
            case .granted: return "Allowed"
            case .notAsked: return "Not asked"
            case .denied: return "Not allowed"
            case .notRunning: return "Not asked"
            }
        }
    }

    static let known: [Browser] = [
        Browser(bundleID: "com.apple.Safari", name: "Safari"),
        Browser(bundleID: "com.google.Chrome", name: "Google Chrome"),
        Browser(bundleID: "com.microsoft.edgemac", name: "Microsoft Edge"),
        Browser(bundleID: "com.brave.Browser", name: "Brave"),
        Browser(bundleID: "company.thebrowser.Browser", name: "Arc"),
        Browser(bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi"),
    ]

    /// The installed browsers, Safari first.
    private(set) var installed: [Browser] = []
    private(set) var statuses: [String: Status] = [:]
    private(set) var asking = false

    @ObservationIgnored private let log = Logger(subsystem: "com.annotate.app", category: "permissions")

    init() { refresh() }

    func status(_ browser: Browser) -> Status { statuses[browser.bundleID] ?? .notRunning }

    /// True when every installed browser allows Automation.
    var allGranted: Bool { installed.allSatisfy { status($0) == .granted } }

    /// Checks without a prompt. Runs off the main thread, because the check can wait for the browser.
    func refresh() {
        installed = Self.known.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil }
        let ids = installed.map(\.bundleID)
        Task.detached(priority: .userInitiated) {
            var result: [String: Status] = [:]
            for id in ids { result[id] = Self.check(bundleID: id, ask: false) }
            await MainActor.run { BrowserAutomation.shared.apply(result) }
        }
    }

    private func apply(_ result: [String: Status]) {
        if result != statuses { statuses = result }
    }

    /// Asks macOS for each installed browser that has not answered. Starts a browser in the
    /// background when it does not run, because macOS asks only for a running app.
    func requestAll() async {
        guard !asking else { return }
        asking = true
        defer { asking = false }
        for browser in installed where status(browser) != .granted {
            if status(browser) == .denied {
                PermissionGuide.show(.browsers)
                continue
            }
            if NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).isEmpty {
                await launchInBackground(browser)
            }
            let id = browser.bundleID
            let result = await Task.detached(priority: .userInitiated) { Self.check(bundleID: id, ask: true) }.value
            statuses[id] = result
            log.info("Automation for \(id, privacy: .public): \(result.label, privacy: .public)")
        }
    }

    func openSystemSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
    }

    func icon(_ browser: Browser) -> NSImage {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) else {
            return NSImage(systemSymbolName: "globe", accessibilityDescription: nil) ?? NSImage()
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    private func launchInBackground(_ browser: Browser) async {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        // Give the browser a moment to accept Apple events.
        try? await Task.sleep(for: .milliseconds(800))
    }

    /// `AEDeterminePermissionToAutomateTarget`. With `ask`, macOS shows its prompt once.
    nonisolated static func check(bundleID: String, ask: Bool) -> Status {
        var address = AEAddressDesc()
        var bytes = Array(bundleID.utf8)
        let created = AECreateDesc(DescType(typeApplicationBundleID), &bytes, bytes.count, &address)
        guard created == noErr else { return .notAsked }
        defer { AEDisposeDesc(&address) }
        let status = AEDeterminePermissionToAutomateTarget(&address, AEEventClass(typeWildCard),
                                                           AEEventID(typeWildCard), ask)
        switch status {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notAsked
        case OSStatus(procNotFound): return .notRunning
        default: return .notAsked
        }
    }
}
