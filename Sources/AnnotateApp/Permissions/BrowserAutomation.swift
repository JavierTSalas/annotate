import AnnotateCore
import AppKit
import CoreServices
import Observation
import os

/// The Automation permission for each browser. With it, a moment saves the page address.
///
/// macOS asks once for each browser, and only while that browser runs. The
/// app name and the window title need no Automation permission. This class
/// asks only when the person presses a button: never during a meeting.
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
            case .denied: return "Not allowed"
            case .notAsked, .notRunning: return "Not asked"
            }
        }
    }

    /// The browsers that the moment probe reads.
    static let known: [Browser] = [
        Browser(bundleID: "com.apple.Safari", name: "Safari"),
        Browser(bundleID: "com.google.Chrome", name: "Chrome"),
        Browser(bundleID: "com.microsoft.edgemac", name: "Edge"),
        Browser(bundleID: "com.brave.Browser", name: "Brave"),
        Browser(bundleID: "company.thebrowser.Browser", name: "Arc"),
        Browser(bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi"),
    ]

    /// The installed browsers, in the order of `known`.
    private(set) var installed: [Browser] = []
    private(set) var statuses: [String: Status] = [:]
    /// The browser that macOS asks about now.
    private(set) var asking: String?
    /// Bundle ids of the running browsers and of the default browser.
    private(set) var primaryIDs: Set<String> = []

    @ObservationIgnored private let log = Logger(subsystem: "com.annotate.app", category: "permissions")
    /// The check can wait for a browser for many seconds. It has its own thread, so that
    /// it never takes one from the shared pool, and a second check waits for the first.
    private nonisolated static let queue = DispatchQueue(label: "com.annotate.browser-automation", qos: .userInitiated)
    @ObservationIgnored private var checking = false

    init() { refresh() }

    func status(_ browser: Browser) -> Status { statuses[browser.bundleID] ?? .notRunning }

    /// The browsers to ask about first: the default browser and each browser that runs now.
    /// Annotate does not open every installed browser only to ask.
    var primaryTargets: [Browser] { installed.filter { primaryIDs.contains($0.bundleID) } }

    /// True when the default browser and the running browsers allow Automation.
    var primaryGranted: Bool {
        let targets = primaryTargets
        return !targets.isEmpty && targets.allSatisfy { status($0) == .granted }
    }

    var anyDenied: Bool { installed.contains { status($0) == .denied } }

    /// Checks without a prompt. The check runs off the main thread, because it can wait for the browser.
    func refresh() {
        let workspace = NSWorkspace.shared
        let found = Self.known.filter { workspace.urlForApplication(withBundleIdentifier: $0.bundleID) != nil }
        if found != installed { installed = found }

        var primary = Set<String>()
        for browser in found where Self.isRunning(browser.bundleID) { primary.insert(browser.bundleID) }
        if let url = URL(string: "https://example.com"), let app = workspace.urlForApplication(toOpen: url),
           let id = Bundle(url: app)?.bundleIdentifier, found.contains(where: { $0.bundleID == id }) {
            primary.insert(id)
        }
        if primary.isEmpty, let first = found.first { primary.insert(first.bundleID) }
        if primary != primaryIDs { primaryIDs = primary }

        guard !checking else { return }
        checking = true
        let ids = found.map(\.bundleID)
        Self.queue.async { [weak self] in
            var result: [String: Status] = [:]
            for id in ids { result[id] = BrowserAutomation.check(bundleID: id, ask: false) }
            let checked = result
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.checking = false
                    self?.apply(checked)
                }
            }
        }
    }

    private func apply(_ result: [String: Status]) {
        guard asking == nil, result != statuses else { return }
        statuses = result
    }

    /// Asks macOS for each of these browsers that has not answered yet. A closed browser opens
    /// hidden first, because macOS asks only about a running app. A refused browser needs
    /// System Settings: the guide opens once for all of them.
    func request(_ browsers: [Browser]) async {
        guard asking == nil else { return }
        var needsSettings = false
        for browser in browsers where status(browser) != .granted {
            if status(browser) == .denied {
                needsSettings = true
                continue
            }
            asking = browser.bundleID
            if !Self.isRunning(browser.bundleID) { await launchHidden(browser) }
            let id = browser.bundleID
            let result = await withCheckedContinuation { done in
                // Its own thread: the person can take a minute to answer macOS.
                Thread.detachNewThread { done.resume(returning: BrowserAutomation.check(bundleID: id, ask: true)) }
            }
            statuses[id] = result
            if result == .denied { needsSettings = true }
            log.info("Automation for \(id, privacy: .public): \(result.label, privacy: .public)")
        }
        asking = nil
        // The macOS prompt took the focus. Give it back to our window.
        NSApp.activate()
        if needsSettings { PermissionGuide.show(.browsers) }
    }

    func openSystemSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
    }

    @ObservationIgnored private var icons: [String: NSImage] = [:]

    func icon(_ browser: Browser) -> NSImage {
        if let icon = icons[browser.bundleID] { return icon }
        let icon = loadIcon(browser)
        icons[browser.bundleID] = icon
        return icon
    }

    private func loadIcon(_ browser: Browser) -> NSImage {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) else {
            return NSImage(systemSymbolName: "globe", accessibilityDescription: nil) ?? NSImage()
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    private static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private func launchHidden(_ browser: Browser) async {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.addsToRecentItems = false
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        // Give the browser a moment to accept Apple events.
        try? await Task.sleep(for: .milliseconds(800))
    }

    /// `AEDeterminePermissionToAutomateTarget`. With `ask`, macOS shows its prompt once.
    nonisolated static func check(bundleID: String, ask: Bool) -> Status {
        var address = AEAddressDesc()
        let bytes = Array(bundleID.utf8)
        let created = bytes.withUnsafeBytes { buffer in
            AECreateDesc(DescType(typeApplicationBundleID), buffer.baseAddress, buffer.count, &address)
        }
        guard created == OSErr(noErr) else { return .notAsked }
        defer { AEDisposeDesc(&address) }
        let status = AEDeterminePermissionToAutomateTarget(&address, AEEventClass(typeWildCard),
                                                           AEEventID(typeWildCard), ask)
        switch Int(status) {
        case Int(noErr): return .granted
        case errAEEventNotPermitted: return .denied
        case errAEEventWouldRequireUserConsent: return .notAsked
        case procNotFound: return .notRunning
        default: return .notAsked
        }
    }
}
