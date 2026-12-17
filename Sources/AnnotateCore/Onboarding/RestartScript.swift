import Foundation

/// The shell helper that starts Annotate again after the running copy ends.
///
/// The app starts one helper and quits. The helper waits for the old process
/// to end, lets macOS forget it, and starts the new copy. macOS can open a
/// copy by itself in that time ("Quit & Reopen" in System Settings), and so
/// can the person. Then the helper starts no second copy.
public struct RestartScript: Equatable, Sendable {
    /// The tools of the script. Tests replace them.
    public struct Tools: Equatable, Sendable {
        public var kill = "/bin/kill"
        public var ps = "/bin/ps"
        public var sleep = "/bin/sleep"
        public var pgrep = "/usr/bin/pgrep"

        public init() {}
    }

    /// The process that must end first.
    public var pid: Int32
    /// The user of that process. Copies of other users do not count.
    public var uid: UInt32
    /// The name of the app process, for example "Annotate".
    public var processName: String
    /// The shell command that starts the new copy.
    public var start: String
    public var tools = Tools()

    public init(pid: Int32, uid: UInt32, processName: String, start: String) {
        self.pid = pid
        self.uid = uid
        self.processName = processName
        self.start = start
    }

    /// The script for `/bin/sh -c`.
    public var text: String {
        [
            // 1. Wait for the old copy to end. A process that ended, but that its parent
            //    did not collect, stays in the process table in state Z. That is the end too.
            "while \(tools.kill) -0 \(pid) 2>/dev/null; do",
            "  case \"$(\(tools.ps) -o state= -p \(pid) 2>/dev/null)\" in Z*) break;; esac",
            "  \(tools.sleep) 0.1",
            "done",
            // 2. Let macOS forget the old copy.
            "\(tools.sleep) 0.3",
            // 3. A copy runs already: start no second one.
            "if \(tools.pgrep) -x -U \(uid) \(Self.quoted(processName)) >/dev/null 2>&1; then exit 0; fi",
            // 4. Start the new copy.
            start,
        ].joined(separator: "\n")
    }

    /// The command that opens an app bundle. `-n` starts a new copy also when macOS still lists the old one.
    public static func open(bundle path: String) -> String {
        "/usr/bin/open -n \(quoted(path))"
    }

    /// The command that starts a bare executable in the background.
    public static func run(executable path: String) -> String {
        "\(quoted(path)) >/dev/null 2>&1 &"
    }

    /// A path in single quotes, safe for the shell.
    public static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
