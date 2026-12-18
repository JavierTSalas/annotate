import Foundation

/// A dev build of Annotate that waits on this Mac, ready to install.
///
/// `scripts/dev/stage.sh` builds the main line, signs it and puts it in
/// `~/Library/Application Support/Annotate/Dev Builds/`, with `latest.json` beside it.
/// The app reads that file and offers "Restart to update". The click of the person is the
/// yes for the swap: no agent, no Terminal window.
public struct DevBuild: Codable, Equatable, Sendable {
    /// The marketing version, for example "0.1.0".
    public var version: String
    /// CFBundleVersion: the commit count of the main line.
    public var build: Int
    /// The short commit of the build.
    public var commit: String
    /// The branch the build came from.
    public var branch: String
    /// When the build was staged.
    public var builtAt: Date
    /// Commit subjects since the installed build, newest first.
    public var changes: [String]
    /// The staged app bundle.
    public var app: String
    /// The `stage.sh` that made the build. The app runs it for "Check now" and the automatic switch.
    public var stage: String?

    public init(version: String, build: Int, commit: String, branch: String,
                builtAt: Date, changes: [String], app: String, stage: String? = nil) {
        self.version = version
        self.build = build
        self.commit = commit
        self.branch = branch
        self.builtAt = builtAt
        self.changes = changes
        self.app = app
        self.stage = stage
    }

    enum CodingKeys: String, CodingKey {
        case version, build, commit, branch, changes, app, stage
        case builtAt = "built_at"
    }

    /// The folder of staged builds.
    public static func folder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/Annotate/Dev Builds", isDirectory: true)
    }

    /// The file that names the newest staged build.
    public static func manifestURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        folder(home: home).appendingPathComponent("latest.json")
    }

    /// Reads `latest.json`. Nil when there is none or it does not parse.
    public static func read(_ url: URL) -> DevBuild? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decode(data)
    }

    public static func decode(_ data: Data) throws -> DevBuild {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(DevBuild.self, from: data)
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }

    /// True when this build is newer than the running one and its app is on disk.
    public func isOffer(installedBuild: Int, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        build > installedBuild && exists(app)
    }

    /// One line for a row: "Build 431 · 3 changes".
    public var summary: String {
        let n = changes.count
        let what = n == 0 ? "" : n == 1 ? " · 1 change" : " · \(n) changes"
        return "Build \(build)\(what)"
    }
}

/// The shell command that swaps the installed app for a staged dev build and starts it.
///
/// It runs inside `RestartScript`, after the old process has ended. Every check comes before
/// the first change. The old copy moves to `Dev Builds/previous/`, so a bad build can be put
/// back by hand. When the swap fails half way, the old copy goes back and starts again.
public struct DevSwap: Equatable, Sendable {
    /// The tools of the script. Tests replace them.
    public struct Tools: Equatable, Sendable {
        public var codesign = "/usr/bin/codesign"
        public var open = "/usr/bin/open"
        public var logger = "/usr/bin/logger"

        public init() {}
    }

    public var staged: String
    public var installed: String
    public var previous: String
    public var tools = Tools()

    public init(staged: String, installed: String, previous: String) {
        self.staged = staged
        self.installed = installed
        self.previous = previous
    }

    /// The command, for `RestartScript.start`.
    public var command: String {
        let q = RestartScript.quoted
        let new = q(staged), app = q(installed), old = q(previous)
        let sign = q(tools.codesign), open = q(tools.open)
        return [
            "log() { \(q(tools.logger)) -t annotate-update \"$*\"; }",
            "back() { log \"$1\"; \(open) -n \(app); exit 1; }",
            "[ -d \(new) ] || back 'no staged app'",
            "\(sign) --verify --deep --strict \(new) >/dev/null 2>&1 || back 'the staged app has no valid signature'",
            // macOS keeps Screen Recording, Accessibility and the Keychain item for code that meets
            // the designated requirement of the installed copy. A new build must meet it too.
            "REQ=$(\(sign) -d -r- \(app) 2>&1 | sed -n 's/^#* *designated => //p')",
            "[ -n \"$REQ\" ] || back 'the installed app has no designated requirement'",
            "\(sign) --verify -R \"=$REQ\" \(new) >/dev/null 2>&1 || back 'the staged app does not meet the requirement of the installed app'",
            "rm -rf \(old)",
            "mkdir -p \"$(dirname \(old))\"",
            "mv \(app) \(old) || back 'cannot move the installed app'",
            "if ! mv \(new) \(app); then mv \(old) \(app); back 'cannot move the staged app'; fi",
            "log 'installed'",
            "\(open) -n \(app)",
            // A second open after the start brings the window to the desktop in view,
            // also when the person sits on a full-screen desktop.
            "sleep 3",
            "\(open) \(app)",
        ].joined(separator: "\n")
    }
}

/// The LaunchAgent that stages each new main line build: the switch "Build updates automatically".
/// `scripts/dev/auto.sh` writes the same file.
public struct DevAgent: Equatable, Sendable {
    public static let label = "app.annotate.devbuilds"
    /// Seconds between two checks. A check with nothing new is one `git fetch`.
    public static let interval = 120

    /// The `stage.sh` the agent runs.
    public var stage: String
    /// Where its output goes.
    public var log: String

    public init(stage: String, log: String) {
        self.stage = stage
        self.log = log
    }

    public static func plistURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    public static func logURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        DevBuild.folder(home: home).appendingPathComponent("stage.log")
    }

    /// The property list of the agent.
    public func plist() throws -> Data {
        let doc: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": ["/bin/bash", stage],
            "StartInterval": Self.interval,
            "RunAtLoad": true,
            "ProcessType": "Background",
            "LowPriorityIO": true,
            "EnvironmentVariables": ["PATH": "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"],
            "StandardOutPath": log,
            "StandardErrorPath": log,
        ]
        return try PropertyListSerialization.data(fromPropertyList: doc, format: .xml, options: 0)
    }

    /// The `stage.sh` of an agent file. Nil when the file is missing or names no script.
    public static func stageScript(inPlist data: Data) -> String? {
        guard let doc = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let args = doc["ProgramArguments"] as? [String] else { return nil }
        return args.last { $0.hasSuffix("stage.sh") }
    }

    /// The last line of the log that says something, without the color of the arrow.
    public static func lastLine(ofLog text: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).map {
            $0.replacingOccurrences(of: "\u{1B}[1;38;2;255;91;69m==>\u{1B}[0m ", with: "")
                .trimmingCharacters(in: .whitespaces)
        }
        return lines.last { !$0.isEmpty && !$0.hasPrefix("[") && !$0.hasPrefix("Building for") && !$0.hasPrefix("Compiling") }
    }
}
