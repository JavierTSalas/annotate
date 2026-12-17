import Foundation

// The control protocol between the `annotate` CLI and the running app.
//
// Transport: a Unix domain socket. Each message is one JSON object on one
// line. The client writes one request line and reads one response line.
// Keys use snake_case, like the session files.

/// The commands that the app accepts on its control socket.
public enum ControlCommand: String, Codable, Sendable, CaseIterable {
    case status
    case pen
    case tool
    case draw
    case undo
    case redo
    case clear
    case mode
    case bench
    case hotkey
    /// `value`: start, stop or status. Starts or stops a recording session.
    case record
    /// `value`: status, now or unlock. The app owns the Google sign-in in
    /// the Keychain, so the CLI asks it to sync while it runs. `path`: a
    /// session folder to queue first, for `now`.
    case sync
}

/// One request line.
public struct ControlRequest: Codable, Sendable, Equatable {
    public var id: Int
    public var cmd: ControlCommand
    /// `pen`: on, off or toggle. `tool`: pencil or eraser. `mode`: screen,
    /// whiteboard or playground. `hotkey`: tap or hold.
    public var value: String?
    /// `draw`: strokes in display fractions. Each stroke is a list of points.
    public var strokes: [[InkPoint]]?
    /// `draw`: the display index, as listed by `status`. Default 0.
    public var display: Int?
    /// `draw`: time between two mouse events, in milliseconds. 0 sends the
    /// events in one burst.
    public var intervalMs: Int?
    /// `bench`: samples for each measure.
    public var samples: Int?
    /// `sync now`: a session folder to queue first.
    public var path: String?

    public init(id: Int = 1, cmd: ControlCommand, value: String? = nil, strokes: [[InkPoint]]? = nil,
                display: Int? = nil, intervalMs: Int? = nil, samples: Int? = nil, path: String? = nil) {
        self.path = path
        self.id = id
        self.cmd = cmd
        self.value = value
        self.strokes = strokes
        self.display = display
        self.intervalMs = intervalMs
        self.samples = samples
    }
}

/// One response line.
public struct ControlResponse: Codable, Sendable, Equatable {
    public var id: Int
    public var ok: Bool
    public var error: String?
    /// The state after the command. Every successful command returns it.
    public var status: ControlStatus?
    public var bench: BenchReport?
    /// `sync`: the sign-in and the queue, as the app sees them.
    public var sync: ControlSyncReport?
    /// Time the app spent on the command, in milliseconds.
    public var handledMs: Double?

    public init(id: Int, ok: Bool, error: String? = nil, status: ControlStatus? = nil,
                bench: BenchReport? = nil, sync: ControlSyncReport? = nil, handledMs: Double? = nil) {
        self.sync = sync
        self.id = id
        self.ok = ok
        self.error = error
        self.status = status
        self.bench = bench
        self.handledMs = handledMs
    }

    public static func failure(_ id: Int, _ message: String) -> ControlResponse {
        ControlResponse(id: id, ok: false, error: message)
    }
}

/// The answer to `sync`.
public struct ControlSyncReport: Codable, Sendable, Equatable {
    public enum KeychainAccess: String, Codable, Sendable {
        /// The app reads its sign-in without a dialog.
        case ok
        /// Reading the sign-in needs the person's OK. `sync unlock` asks.
        case needsAccess = "needs_access"
        /// No sign-in stored.
        case none
    }

    public var signedIn: Bool
    public var account: String?
    public var keychain: KeychainAccess
    public var jobs: [SyncJob]

    public init(signedIn: Bool, account: String? = nil, keychain: KeychainAccess, jobs: [SyncJob]) {
        self.signedIn = signedIn
        self.account = account
        self.keychain = keychain
        self.jobs = jobs
    }
}

/// The state of the app, as `annotate status` shows it.
public struct ControlStatus: Codable, Sendable, Equatable {
    public struct Display: Codable, Sendable, Equatable {
        public var index: Int
        public var id: UInt32
        public var widthPt: Double
        public var heightPt: Double
        public var scale: Double
        public var main: Bool

        public init(index: Int, id: UInt32, widthPt: Double, heightPt: Double, scale: Double, main: Bool) {
            self.index = index
            self.id = id
            self.widthPt = widthPt
            self.heightPt = heightPt
            self.scale = scale
            self.main = main
        }
    }

    /// Window numbers of the app. Capture excludes `bar` and `wheel` from
    /// the recording and keeps `overlays`, so that the ink is recorded.
    public struct Windows: Codable, Sendable, Equatable {
        public var overlays: [Int]
        public var bar: Int?
        public var wheel: Int?
        /// The playground prompt card.
        public var coach: Int?

        public init(overlays: [Int] = [], bar: Int? = nil, wheel: Int? = nil, coach: Int? = nil) {
            self.overlays = overlays
            self.bar = bar
            self.wheel = wheel
            self.coach = coach
        }

        /// The windows to keep out of a recording and out of moment frames.
        public var excludedFromCapture: [Int] { [bar, wheel, coach].compactMap { $0 } }
    }

    public var version: String
    public var pen: Bool
    public var tool: Tool
    public var mode: CanvasMode
    public var strokes: Int
    public var canUndo: Bool
    public var canRedo: Bool
    /// Milliseconds until the ink fades, when a fade is due.
    public var expiresInMs: Int64?
    public var expiryMs: Int64
    public var recording: Bool
    /// The session folder that receives moments, when one is open.
    public var session: String?
    public var moments: Int
    public var hotkey: String
    /// Key-downs and key-ups of the main hotkey since launch. Spike 6 compares them.
    public var hotkeyPresses: Int
    public var hotkeyReleases: Int
    public var displays: [Display]
    public var windows: Windows

    public init(version: String = AnnotateVersion.current, pen: Bool = false, tool: Tool = .pencil,
                mode: CanvasMode = .screen, strokes: Int = 0, canUndo: Bool = false, canRedo: Bool = false,
                expiresInMs: Int64? = nil, expiryMs: Int64 = 60_000, recording: Bool = false,
                session: String? = nil, moments: Int = 0, hotkey: String = "⌃⌥A",
                hotkeyPresses: Int = 0, hotkeyReleases: Int = 0,
                displays: [Display] = [], windows: Windows = .init()) {
        self.version = version
        self.pen = pen
        self.tool = tool
        self.mode = mode
        self.strokes = strokes
        self.canUndo = canUndo
        self.canRedo = canRedo
        self.expiresInMs = expiresInMs
        self.expiryMs = expiryMs
        self.recording = recording
        self.session = session
        self.moments = moments
        self.hotkey = hotkey
        self.hotkeyPresses = hotkeyPresses
        self.hotkeyReleases = hotkeyReleases
        self.displays = displays
        self.windows = windows
    }
}

/// The result of `annotate bench`.
public struct BenchReport: Codable, Sendable, Equatable {
    public struct Measure: Codable, Sendable, Equatable {
        public var name: String
        /// What the measure covers, in one sentence.
        public var detail: String
        public var targetMs: Double
        public var samples: Int
        public var p50Ms: Double
        public var p95Ms: Double
        public var maxMs: Double
        /// A measure passes when its 95th percentile is at or below the target.
        public var passed: Bool { p95Ms <= targetMs }

        public init(name: String, detail: String, targetMs: Double, samplesMs: [Double]) {
            self.name = name
            self.detail = detail
            self.targetMs = targetMs
            let sorted = samplesMs.sorted()
            self.samples = sorted.count
            self.p50Ms = BenchReport.percentile(sorted, 0.50)
            self.p95Ms = BenchReport.percentile(sorted, 0.95)
            self.maxMs = sorted.last ?? 0
        }

        private enum CodingKeys: String, CodingKey {
            case name, detail, targetMs, samples, p50Ms, p95Ms, maxMs, passed
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
            targetMs = try c.decode(Double.self, forKey: .targetMs)
            samples = try c.decode(Int.self, forKey: .samples)
            p50Ms = try c.decode(Double.self, forKey: .p50Ms)
            p95Ms = try c.decode(Double.self, forKey: .p95Ms)
            maxMs = try c.decode(Double.self, forKey: .maxMs)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(name, forKey: .name)
            try c.encode(detail, forKey: .detail)
            try c.encode(targetMs, forKey: .targetMs)
            try c.encode(samples, forKey: .samples)
            try c.encode(p50Ms, forKey: .p50Ms)
            try c.encode(p95Ms, forKey: .p95Ms)
            try c.encode(maxMs, forKey: .maxMs)
            try c.encode(passed, forKey: .passed)
        }
    }

    /// The hard ceiling for any interaction.
    public static let ceilingMs: Double = 300

    public var measures: [Measure]
    public var passed: Bool { !measures.isEmpty && measures.allSatisfy(\.passed) }

    public init(measures: [Measure]) {
        self.measures = measures
    }

    /// Nearest-rank percentile of sorted values. 0 for no values.
    public static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let rank = Int((p * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }

    /// A text table for the terminal.
    public func table() -> String {
        func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }
        func lpad(_ s: String, _ n: Int) -> String { s.count >= n ? s : String(repeating: " ", count: n - s.count) + s }
        func ms(_ v: Double) -> String { lpad(String(format: "%.2f ms", v), 10) }
        var lines = [pad("measure", 24) + lpad("target", 10) + lpad("p50", 10) + lpad("p95", 10) + lpad("max", 10) + "  result"]
        for m in measures {
            lines.append(pad(m.name, 24) + ms(m.targetMs) + ms(m.p50Ms) + ms(m.p95Ms) + ms(m.maxMs)
                         + "  " + (m.passed ? "pass" : "FAIL"))
        }
        lines.append(passed ? "PASS: every measure is within its target." : "FAIL: a measure is over its target.")
        return lines.joined(separator: "\n")
    }
}

/// Where the app listens.
public enum ControlPaths {
    /// The environment variable that overrides the socket path, for tests.
    public static let environmentKey = "ANNOTATE_CONTROL_SOCKET"

    /// `~/Library/Application Support/Annotate/control.sock` on macOS.
    public static func socketURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = environment[environmentKey], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        return supportFolder().appendingPathComponent("control.sock")
    }

    public static func supportFolder() -> URL {
        #if os(macOS)
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        #else
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share", isDirectory: true)
        #endif
        return base.appendingPathComponent("Annotate", isDirectory: true)
    }
}
