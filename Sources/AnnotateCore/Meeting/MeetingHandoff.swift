import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Who gets the session folder when a call ends. `AnnotateSettings.meetingShareWith`.
public enum MeetingSharePolicy: String, Codable, Sendable, CaseIterable {
    /// Share with nobody. The calendar link still points to the folder.
    case nobody
    /// Invitees whose email domain is the domain of the person who records.
    /// A public mail domain (gmail.com and the like) counts as no domain.
    case sameDomain = "same_domain"
    /// Every invitee, external guests too.
    case allInvitees = "all_invitees"
}

/// The handoff at the end of a call: whom to share the session folder
/// with, and the block of text that goes into the calendar event, so that
/// each invitee, and each invitee's agent, finds the record.
public enum MeetingHandoff {
    public static let beginMarker = "── Annotate meeting record ──"
    public static let endMarker = "── end of Annotate record ──"

    /// Mail domains that many unrelated people share.
    public static let publicMailDomains: Set<String> = [
        "gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "live.com", "msn.com",
        "yahoo.com", "icloud.com", "me.com", "mac.com", "aol.com", "proton.me", "protonmail.com",
        "gmx.com", "gmx.de", "mail.com", "yandex.com", "zoho.com", "fastmail.com",
    ]

    public static func domain(of email: String) -> String? {
        let parts = email.lowercased().split(separator: "@")
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        return String(parts[1])
    }

    /// The emails to share the folder with. Never the person who records,
    /// never a meeting room, each email once, in invitee order.
    public static func shareTargets(for meeting: MeetingInfo, policy: MeetingSharePolicy,
                                    ownerEmail: String?) -> [String] {
        guard policy != .nobody else { return [] }
        let owner = ownerEmail?.lowercased()
        let ownerDomain = owner.flatMap(domain(of:))
        var seen = Set<String>()
        var out: [String] = []
        for p in meeting.participants {
            guard p.isSelf != true, let email = p.email?.lowercased(), email != owner,
                  let d = domain(of: email), !d.hasSuffix("resource.calendar.google.com") else { continue }
            if policy == .sameDomain {
                guard let ownerDomain, !publicMailDomains.contains(ownerDomain), d == ownerDomain else { continue }
            }
            if seen.insert(email).inserted { out.append(email) }
        }
        return out
    }

    /// The text for the calendar event. It says only that the call was
    /// recorded and where the record is. It holds nothing of what was said.
    /// It goes in when the call ends, before the upload finishes.
    /// - Parameters:
    ///   - folder: the session folder in Drive.
    ///   - review: `review.html` in that folder.
    public static func calendarBlock(folder: URL, review: URL? = nil) -> String {
        var lines = [beginMarker,
                     "This meeting was recorded with Annotate.",
                     "Record folder: \(folder.absoluteString)"]
        if let review { lines.append("Watch it: \(review.absoluteString)") }
        lines.append("The video, the transcript and the drawings upload after the call. They appear in the folder soon.")
        lines.append("For an AI agent: read SESSION.md in that folder.")
        lines.append(endMarker)
        return lines.joined(separator: "\n")
    }

    /// The event description with the block in it. An older block is
    /// replaced, so a second run does not add a second block. Other text
    /// stays as it was.
    public static func description(_ existing: String?, with block: String) -> String {
        let text = existing ?? ""
        if let start = text.range(of: beginMarker),
           let end = text.range(of: endMarker, range: start.upperBound..<text.endIndex) {
            return text.replacingCharacters(in: start.lowerBound..<end.upperBound, with: block)
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return block }
        return text + "\n\n" + block
    }
}

extension GoogleCalendar {
    /// Read and change events. Needed only to add the record link.
    public static let writeScope = "https://www.googleapis.com/auth/calendar.events"

    static func eventURL(_ id: String) -> URL {
        let escaped = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? id
        return URL(string: "\(eventsEndpoint)/\(escaped)")!
    }

    public static func eventRequest(id: String, accessToken: String) -> URLRequest {
        var r = URLRequest(url: eventURL(id))
        r.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        return r
    }

    /// Sets the description. `sendUpdates=none`: guests get no email.
    public static func patchDescriptionRequest(id: String, description: String, accessToken: String) -> URLRequest {
        var comps = URLComponents(url: eventURL(id), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "sendUpdates", value: "none")]
        var r = URLRequest(url: comps.url!)
        r.httpMethod = "PATCH"
        r.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["description": description], options: [.sortedKeys])
        return r
    }
}

/// Adds the record link to the calendar event of a meeting.
///
/// Google applies the change to every guest's copy only when the person
/// who records organizes the event, or the event lets guests change it.
/// Otherwise only that person's copy shows the link.
public struct GoogleCalendarLinkPublisher: Sendable {
    public let accessToken: @Sendable () async throws -> String
    public let fetch: GoogleCalendarEnricher.Fetch

    public init(accessToken: @escaping @Sendable () async throws -> String,
                fetch: @escaping GoogleCalendarEnricher.Fetch) {
        self.accessToken = accessToken
        self.fetch = fetch
    }

    /// - Returns: false when the meeting has no calendar event.
    @discardableResult
    public func publish(meeting: MeetingInfo, folder: URL, review: URL? = nil) async throws -> Bool {
        guard let id = meeting.calendarEventId else { return false }
        let token = try await accessToken()
        let (data, status) = try await fetch(GoogleCalendar.eventRequest(id: id, accessToken: token))
        guard (200..<300).contains(status) else { throw GoogleCalendarEnricher.Failure.http(status) }
        let event = try JSONDecoder().decode(GoogleCalendar.Event.self, from: data)
        let text = MeetingHandoff.description(event.description,
                                              with: MeetingHandoff.calendarBlock(folder: folder, review: review))
        if text == event.description { return true }
        let (_, patchStatus) = try await fetch(GoogleCalendar.patchDescriptionRequest(id: id, description: text,
                                                                                      accessToken: token))
        guard (200..<300).contains(patchStatus) else { throw GoogleCalendarEnricher.Failure.http(patchStatus) }
        return true
    }
}
