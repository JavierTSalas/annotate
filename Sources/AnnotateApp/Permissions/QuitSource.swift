import AppKit
import os

/// Says which process asked Annotate to quit.
///
/// A restart that nobody expects is hard to explain from the log alone: a menu
/// item, a restart of Annotate, the Dock and "Quit & Reopen" of System Settings
/// all end in the same quit. This line tells them apart.
@MainActor
enum QuitSource {
    private static let log = Logger(subsystem: "com.annotate.app", category: "lifecycle")
    /// 'spid': the process id of the sender of an Apple event.
    private static let senderPID: AEKeyword = 0x7370_6964

    /// The sender of the quit that runs now.
    static var current: String {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let pid = event.attributeDescriptor(forKeyword: senderPID)?.int32Value, pid != 0 else {
            return "Annotate itself (a menu item, a restart or a command)"
        }
        return describe(pid: pid, own: ProcessInfo.processInfo.processIdentifier) { NSRunningApplication(processIdentifier: $0) }
    }

    /// The text for the sender of a quit Apple event.
    static func describe(pid: pid_t, own: pid_t, app: (pid_t) -> NSRunningApplication?) -> String {
        if pid == own { return "Annotate itself, by an Apple event" }
        let sender = app(pid)
        let name = sender?.bundleIdentifier ?? sender?.localizedName ?? "a process with no app"
        return "\(name), pid \(pid)"
    }

    /// Writes one line to the log. `applicationShouldTerminate` calls it.
    static func note() {
        let sender = current
        log.notice("Quit asked by \(sender, privacy: .public)")
    }
}
