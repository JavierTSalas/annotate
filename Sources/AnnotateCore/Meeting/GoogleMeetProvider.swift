import Foundation

/// Google Meet in a browser tab, or as an installed web app.
///
/// What it reads:
/// - The address `https://meet.google.com/abc-defg-hij`, when the source
///   gives one.
/// - The window title. Meet sets the tab title to `Meet - abc-defg-hij`, or
///   `Meet - <event title>`. The browser adds its own name, a profile name
///   and a media note such as `Microphone recording`.
///
/// The home page (`Google Meet`, `meet.google.com/landing`) is not a meeting.
public struct GoogleMeetProvider: MeetingProvider {
    public let id = MeetingProviderID.googleMeet
    public let displayName = "Google Meet"
    /// Meet has no native Mac app. The web app installs as a browser app
    /// shim, such as `com.google.Chrome.app.<id>`.
    public let nativeAppBundleIDs: [String] = []
    public static let host = "meet.google.com"

    public init() {}

    /// `abc-defg-hij`: 3, 4 and 3 lowercase letters.
    public static func isMeetingCode(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.map(\.count) == [3, 4, 3] else { return false }
        return parts.allSatisfy { $0.allSatisfy { $0.isASCII && $0.isLowercase && $0.isLetter } }
    }

    public static func joinURL(code: String) -> String { "https://\(host)/\(code)" }

    public func match(_ signal: MeetingSignal) -> MeetingMatch? {
        let fromURL = signal.url.flatMap(Self.parseURL)
        let fromTitle = signal.title.flatMap(Self.parseTitle)
        if signal.url != nil, fromURL == nil {
            // The source gave an address and it is not a Meet call.
            return nil
        }
        guard fromURL != nil || fromTitle != nil else { return nil }
        // An app that is neither a browser nor a browser app cannot show Meet.
        guard BrowserCatalog.isBrowser(signal.appBundleID) else { return nil }

        let code = fromURL?.code ?? fromTitle?.code
        var title = fromTitle?.title
        if title == code { title = nil }
        let meeting = MeetingInfo(provider: id, providerName: displayName, title: title, code: code,
                                  url: code.map(Self.joinURL) ?? signal.url, app: signal.appBundleID)
        return MeetingMatch(meeting: meeting, capturingMedia: fromTitle?.capturingMedia ?? false)
    }

    public func meetingCode(inText text: String) -> String? {
        // `meet.google.com/abc-defg-hij`, in a link or plain text.
        var rest = Substring(text)
        while let r = rest.range(of: Self.host + "/") {
            let tail = rest[r.upperBound...].prefix { $0.isLetter || $0 == "-" }
            let candidate = String(tail.prefix(12)).lowercased()
            if Self.isMeetingCode(candidate) { return candidate }
            rest = rest[r.upperBound...]
        }
        return nil
    }

    // MARK: Parsing

    struct URLFacts: Equatable { var code: String? }

    /// A Meet call address. `meet.google.com/abc-defg-hij` gives a code.
    /// `meet.google.com/lookup/...` is a call without a known code. Other
    /// Meet pages and other hosts give nil.
    static func parseURL(_ text: String) -> URLFacts? {
        guard let comps = URLComponents(string: text), comps.host?.lowercased() == host else { return nil }
        let path = comps.path.split(separator: "/").map(String.init)
        guard let first = path.first?.lowercased() else { return nil }
        if isMeetingCode(first) { return URLFacts(code: first) }
        if first == "lookup", path.count >= 2 { return URLFacts(code: nil) }
        return nil
    }

    struct TitleFacts: Equatable {
        var code: String?
        var title: String?
        var capturingMedia: Bool
    }

    /// Words that browsers add to a window title while a tab records.
    static let mediaNotes = ["camera or microphone recording", "camera and microphone recording",
                             "microphone recording", "camera recording", "recording",
                             "audio playing", "sharing this tab", "sharing this window", "sharing your screen"]

    /// Separators that browsers and Meet put in titles.
    static let separators = [" - ", " – ", " — ", " | "]

    static func parseTitle(_ raw: String) -> TitleFacts? {
        // Browsers can put a non-breaking or zero-width space in titles.
        let cleaned = raw.replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .trimmingCharacters(in: .whitespaces)
        var parts = [cleaned]
        for sep in separators {
            parts = parts.flatMap { $0.components(separatedBy: sep) }
        }
        parts = parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }

        var capturing = false
        // Chrome puts a media note in the title as a part or as a suffix
        // such as "Meet - abc-defg-hij - Microphone recording".
        parts = parts.filter { part in
            let lower = part.lowercased()
            if mediaNotes.contains(where: { lower == $0 }) { capturing = true; return false }
            return true
        }

        guard let meetIndex = parts.firstIndex(where: { $0 == "Meet" || $0 == "Google Meet" }) else {
            // A bare code as the title, as a web app window can show it.
            if let first = parts.first, isMeetingCode(first) {
                return TitleFacts(code: first, title: nil, capturingMedia: capturing)
            }
            return nil
        }
        let next = parts.index(after: meetIndex)
        guard next < parts.count else { return nil } // "Google Meet": the home page.
        let value = stripMorePages(parts[next])
        if isMeetingCode(value) { return TitleFacts(code: value, title: nil, capturingMedia: capturing) }
        if isBrowserName(value) { return nil }
        return TitleFacts(code: nil, title: value, capturingMedia: capturing)
    }

    /// Edge adds "and 3 more pages" to the active tab title.
    static func stripMorePages(_ text: String) -> String {
        guard let r = text.range(of: " and ", options: .backwards) else { return text }
        let tail = text[r.upperBound...].split(separator: " ")
        if tail.count == 3, Int(tail[0]) != nil, tail[1] == "more", tail[2].hasPrefix("page") {
            return String(text[..<r.lowerBound])
        }
        return text
    }

    static func isBrowserName(_ text: String) -> Bool {
        let names = BrowserCatalog.browsers.map(\.name) + ["Chrome", "Edge", "Mozilla Firefox"]
        return names.contains { $0.caseInsensitiveCompare(text) == .orderedSame }
    }
}
