import Foundation

/// One thing on the Mac that can show a meeting: a window of an app, or a
/// browser tab. The macOS layer reads them; providers only parse them.
public struct MeetingSignal: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// A window. For a browser it shows only the active tab.
        case window
        /// A browser tab, read from the browser itself.
        case tab
    }

    public var kind: Kind
    /// Bundle id of the app that owns the window or the tab.
    public var appBundleID: String
    public var appName: String?
    /// The window title, or the tab title.
    public var title: String?
    /// The page address, when the source can read it.
    public var url: String?
    /// The window number (`CGWindowID`), when the signal is a window. The
    /// capture layer can record this window alone, for example the screen
    /// that another person shares in Meet.
    public var windowID: UInt32?

    // Spelled so that snake_case JSON (`app_bundle_id`, `window_id`) round-trips.
    enum CodingKeys: String, CodingKey {
        case kind, appName, title, url
        case appBundleID = "appBundleId"
        case windowID = "windowId"
    }

    public init(kind: Kind = .window, appBundleID: String, appName: String? = nil,
                title: String? = nil, url: String? = nil, windowID: UInt32? = nil) {
        self.windowID = windowID
        self.kind = kind
        self.appBundleID = appBundleID
        self.appName = appName
        self.title = title
        self.url = url
    }
}

/// What a provider found in one signal.
public struct MeetingMatch: Sendable, Equatable {
    public var meeting: MeetingInfo
    /// True when the signal itself shows that a call runs, for example a
    /// browser title that says the tab records the microphone. False means
    /// "a meeting page is open", which can also be the lobby.
    public var capturingMedia: Bool
    /// The window that showed the meeting, from `MeetingSignal.windowID`.
    public var windowID: UInt32?

    public init(meeting: MeetingInfo, capturingMedia: Bool = false, windowID: UInt32? = nil) {
        self.windowID = windowID
        self.meeting = meeting
        self.capturingMedia = capturingMedia
    }
}

/// A meeting app. Add a provider to support another app: Zoom, Teams, Slack
/// huddles. The detector, the session format, the recording offer and the
/// calendar match do not change.
public protocol MeetingProvider: Sendable {
    var id: MeetingProviderID { get }
    /// For people, for example "Google Meet".
    var displayName: String { get }
    /// Bundle ids of native apps of this provider. A browser-only provider
    /// returns an empty list.
    var nativeAppBundleIDs: [String] { get }
    /// Parses one window or tab. Returns nil when it is not this provider.
    func match(_ signal: MeetingSignal) -> MeetingMatch?
    /// Finds the meeting code in a calendar event's conference link or
    /// description, so that an event can match the running meeting.
    func meetingCode(inText text: String) -> String?
}

/// Every provider that Annotate knows.
public enum MeetingProviders {
    public static let all: [any MeetingProvider] = [GoogleMeetProvider()]

    public static func provider(_ id: MeetingProviderID) -> (any MeetingProvider)? {
        all.first { $0.id == id }
    }

    /// The first match of any provider in any signal.
    public static func matches(in signals: [MeetingSignal],
                               providers: [any MeetingProvider] = all) -> [MeetingMatch] {
        signals.flatMap { signal in
            providers.compactMap { provider -> MeetingMatch? in
                guard var m = provider.match(signal) else { return nil }
                if m.windowID == nil { m.windowID = signal.windowID }
                return m
            }
        }
    }
}

/// Browsers, and the processes that play and record their audio.
///
/// A browser records the microphone in a helper process. Safari does it in
/// the shared WebKit GPU process. The detector and the meeting audio track
/// need the prefixes of those processes.
public enum BrowserCatalog {
    public struct Browser: Sendable, Equatable {
        public var bundleID: String
        public var name: String
        /// Bundle id prefixes of the processes that carry its audio.
        public var audioProcessPrefixes: [String]
    }

    public static let browsers: [Browser] = [
        Browser(bundleID: "com.google.Chrome", name: "Google Chrome", audioProcessPrefixes: ["com.google.Chrome"]),
        Browser(bundleID: "com.google.Chrome.beta", name: "Chrome Beta", audioProcessPrefixes: ["com.google.Chrome.beta"]),
        Browser(bundleID: "com.google.Chrome.canary", name: "Chrome Canary", audioProcessPrefixes: ["com.google.Chrome.canary"]),
        Browser(bundleID: "com.microsoft.edgemac", name: "Microsoft Edge", audioProcessPrefixes: ["com.microsoft.edgemac"]),
        Browser(bundleID: "com.brave.Browser", name: "Brave", audioProcessPrefixes: ["com.brave.Browser"]),
        Browser(bundleID: "company.thebrowser.Browser", name: "Arc", audioProcessPrefixes: ["company.thebrowser"]),
        Browser(bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi", audioProcessPrefixes: ["com.vivaldi.Vivaldi"]),
        Browser(bundleID: "com.operasoftware.Opera", name: "Opera", audioProcessPrefixes: ["com.operasoftware.Opera"]),
        Browser(bundleID: "org.chromium.Chromium", name: "Chromium", audioProcessPrefixes: ["org.chromium.Chromium"]),
        Browser(bundleID: "com.apple.Safari", name: "Safari", audioProcessPrefixes: ["com.apple.Safari", "com.apple.WebKit"]),
        Browser(bundleID: "org.mozilla.firefox", name: "Firefox", audioProcessPrefixes: ["org.mozilla.firefox", "org.mozilla.plugincontainer"]),
        Browser(bundleID: "app.zen-browser.zen", name: "Zen", audioProcessPrefixes: ["app.zen-browser.zen", "org.mozilla.plugincontainer"]),
    ]

    /// The browser for a bundle id. An installed web app of a Chromium
    /// browser (`com.google.Chrome.app.<id>`) maps to that browser.
    public static func browser(for bundleID: String) -> Browser? {
        if let exact = browsers.first(where: { $0.bundleID == bundleID }) { return exact }
        return browsers
            .filter { bundleID.hasPrefix($0.bundleID + ".app.") }
            .max { $0.bundleID.count < $1.bundleID.count }
    }

    public static func isBrowser(_ bundleID: String) -> Bool { browser(for: bundleID) != nil }

    /// Prefixes of the processes that carry the audio of `bundleID`.
    /// For an app that is not a browser, its own bundle id.
    public static func audioProcessPrefixes(for bundleID: String) -> [String] {
        browser(for: bundleID)?.audioProcessPrefixes ?? [bundleID]
    }

    /// True when one of `processes` (bundle ids) carries the audio of `bundleID`.
    /// A process belongs to the browser with the longest matching prefix, so
    /// a Chrome Canary helper does not count for Chrome.
    public static func anyProcess(_ processes: [String], carriesAudioOf bundleID: String) -> Bool {
        let target = browser(for: bundleID)
        return processes.contains { process in
            guard let target else { return matches(process, prefix: bundleID) }
            return owner(ofAudioProcess: process)?.bundleID == target.bundleID
        }
    }

    /// The browser whose audio a process carries.
    public static func owner(ofAudioProcess process: String) -> Browser? {
        var best: (Browser, Int)?
        for b in browsers {
            for p in b.audioProcessPrefixes where matches(process, prefix: p) {
                if best == nil || p.count > best!.1 { best = (b, p.count) }
            }
        }
        return best?.0
    }

    static func matches(_ process: String, prefix: String) -> Bool {
        process == prefix || process.hasPrefix(prefix + ".")
    }
}
