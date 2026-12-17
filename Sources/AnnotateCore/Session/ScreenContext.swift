import Foundation

/// What was in front of the person: the app, its window and, for a browser,
/// the page. Every field is optional, because each source can be missing or
/// denied. In JSON: `{"app", "bundle_id", "window", "url"}`.
public struct ScreenContext: Codable, Sendable, Equatable, Hashable {
    /// The app name, for example "Google Chrome".
    public var app: String?
    /// For example "com.google.Chrome".
    public var bundleId: String?
    /// The title of the front window.
    public var window: String?
    /// The address of the active browser tab.
    public var url: String?

    public init(app: String? = nil, bundleId: String? = nil, window: String? = nil, url: String? = nil) {
        self.app = app
        self.bundleId = bundleId
        self.window = Self.clean(window)
        self.url = Self.clean(url)
    }

    public var isEmpty: Bool { app == nil && bundleId == nil && window == nil && url == nil }

    /// One line for Markdown: `Google Chrome · Q3 plan - Google Docs · https://…`.
    public var summary: String {
        var parts: [String] = []
        if let app { parts.append(app) }
        if let window, window != app { parts.append(window) }
        if let url { parts.append(url) }
        return parts.joined(separator: " · ")
    }

    /// Trims and caps text. Titles can be long, and an empty title is no title.
    static func clean(_ text: String?) -> String? {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t.count > 500 ? String(t.prefix(500)) : t
    }
}

/// One `screen_changed` entry of the session timeline.
public struct ScreenChange: Codable, Sendable, Equatable {
    public var at: UTCStamp
    public var app: String?
    public var bundleId: String?
    public var window: String?
    public var url: String?

    public init(at: UTCStamp, _ screen: ScreenContext) {
        self.at = at
        app = screen.app
        bundleId = screen.bundleId
        window = screen.window
        url = screen.url
    }

    public var screen: ScreenContext {
        ScreenContext(app: app, bundleId: bundleId, window: window, url: url)
    }
}

/// Turns screen polls into `screen_changed` events.
///
/// A new context must hold for `debounceMs` before it is reported, so a quick
/// Command-Tab through apps reports only where the person stops. The first
/// poll is reported at once. Pure logic: the caller passes monotonic time.
public struct ScreenContextTracker: Sendable, Equatable {
    public var debounceMs: Int64
    /// The last reported context.
    public private(set) var current: ScreenContext?
    private var candidate: ScreenContext?
    private var candidateSince: Int64 = 0

    public init(debounceMs: Int64 = 1_500) {
        self.debounceMs = debounceMs
    }

    /// Feeds one poll. Returns the context to report, if the screen changed.
    public mutating func observe(_ screen: ScreenContext, at now: Int64) -> ScreenContext? {
        guard !screen.isEmpty else { return nil }
        if current == nil {
            current = screen
            candidate = nil
            return screen
        }
        if screen == current {
            candidate = nil
            return nil
        }
        if screen != candidate {
            candidate = screen
            candidateSince = now
        }
        guard now - candidateSince >= debounceMs else { return nil }
        current = screen
        candidate = nil
        return screen
    }

    /// Forgets the state, for a new session.
    public mutating func reset() {
        current = nil
        candidate = nil
    }
}
