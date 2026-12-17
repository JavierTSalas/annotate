import AnnotateCore
import AppKit
import CoreServices

/// Reads what is in front of the person: app, window title and, for a
/// browser, the address of the active tab.
///
/// - App: `NSWorkspace.frontmostApplication`. No permission.
/// - Window title: the window list. macOS gives titles only to apps with the
///   Screen Recording permission, which recording needs anyway.
/// - Address: an Apple Event to the browser. It needs the Automation
///   permission for that browser. The probe never asks: it reads the address
///   only where the person already allowed it, so no prompt appears in a
///   meeting. Onboarding and Settings ask, through `requestAccess`.
enum ScreenProbe {
    /// Browsers that answer an Apple Event for the active tab address.
    static let browsers: [String: String] = [
        "com.apple.Safari": "URL of front document",
        "com.apple.SafariTechnologyPreview": "URL of front document",
        "com.google.Chrome": "URL of active tab of front window",
        "com.google.Chrome.beta": "URL of active tab of front window",
        "com.google.Chrome.canary": "URL of active tab of front window",
        "com.microsoft.edgemac": "URL of active tab of front window",
        "com.brave.Browser": "URL of active tab of front window",
        "com.vivaldi.Vivaldi": "URL of active tab of front window",
        "company.thebrowser.Browser": "URL of active tab of front window",
    ]

    static func isBrowser(_ bundleID: String?) -> Bool { bundleID.map { browsers[$0] != nil } ?? false }

    /// Apple Events and the window list run here, never on the main thread.
    private static let queue = DispatchQueue(label: "Annotate.ScreenProbe", qos: .utility)

    /// The context now. Nil when Annotate itself is in front, so a click on
    /// the bar does not hide the app the person was drawing over.
    @MainActor
    static func current() async -> ScreenContext? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let name = app.localizedName
        let bundleID = app.bundleIdentifier
        let pid = app.processIdentifier
        return await withCheckedContinuation { done in
            queue.async {
                let window = windowTitle(pid: pid)
                let url = bundleID.flatMap { activeTabURL(bundleID: $0) }
                done.resume(returning: ScreenContext(app: name, bundleId: bundleID, window: window, url: url))
            }
        }
    }

    /// The title of the front normal window of a process.
    static func windowTitle(pid: pid_t) -> String? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 else { continue }
            if let name = info[kCGWindowName as String] as? String, !name.isEmpty { return name }
        }
        return nil
    }

    // MARK: Automation

    enum Access: Equatable {
        case granted
        case denied
        /// Never asked. Reading would show a prompt, so the probe skips it.
        case notAsked
        case notRunning
        case unknown(OSStatus)
    }

    /// The Automation permission for a browser. With `ask`, macOS shows its
    /// prompt when the person has not answered yet. Blocks: call off the main thread.
    static func access(bundleID: String, ask: Bool) -> Access {
        var desc = AEAddressDesc()
        let bytes = Array(bundleID.utf8)
        let created = bytes.withUnsafeBytes {
            AECreateDesc(DescType(typeApplicationBundleID), $0.baseAddress, bytes.count, &desc)
        }
        guard created == OSErr(noErr) else { return .unknown(OSStatus(created)) }
        defer { AEDisposeDesc(&desc) }
        let status = AEDeterminePermissionToAutomateTarget(&desc, AEEventClass(typeWildCard),
                                                           AEEventID(typeWildCard), ask)
        switch status {
        case OSStatus(noErr): return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notAsked
        case OSStatus(procNotFound): return .notRunning
        default: return .unknown(status)
        }
    }

    /// Shows the macOS Automation prompt for a running browser, if it has not
    /// been answered. For onboarding and Settings.
    static func requestAccess(bundleID: String) async -> Access {
        await withCheckedContinuation { done in
            queue.async { done.resume(returning: access(bundleID: bundleID, ask: true)) }
        }
    }

    /// The address of the active tab, only when Automation is already allowed.
    static func activeTabURL(bundleID: String) -> String? {
        guard let property = browsers[bundleID], access(bundleID: bundleID, ask: false) == .granted else { return nil }
        let source = "tell application id \"\(bundleID)\" to get \(property)"
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        guard error == nil, let text = result?.stringValue, !text.isEmpty else { return nil }
        // Keep web addresses only, not file paths or internal pages with tokens.
        guard text.hasPrefix("http://") || text.hasPrefix("https://") else { return nil }
        return text
    }
}
