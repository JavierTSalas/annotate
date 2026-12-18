import Foundation

/// The kinds of notification. The raw value is the key in the settings.
public enum NoticeKind: String, CaseIterable, Codable, Sendable {
    case recordingStarted = "recording_started"
    case recordingEnded = "recording_ended"
    case transcriptReady = "transcript_ready"
    case syncDone = "sync_done"
    case syncFailed = "sync_failed"
    case agentFinished = "agent_finished"
    /// The dictionary learned words outside a transcript, for example from an agent.
    case newWords = "new_words"
}

/// A button on a notification.
public struct NoticeAction: Codable, Sendable, Equatable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    /// Open the session in the Sessions window.
    public static let open = NoticeAction(id: "open", title: "Open")
    /// Show the session folder in Finder.
    public static let showInFinder = NoticeAction(id: "show_in_finder", title: "Show in Finder")
    /// Review the new words of the dictionary.
    public static let review = NoticeAction(id: "review", title: "Review")
    /// Combine the session with the one that a crash ended just before it.
    public static let combine = NoticeAction(id: "combine", title: "Combine")
    /// Explain crash recovery and Combine With, in a window.
    public static let learnMore = NoticeAction(id: "learn_crash", title: "Learn More")
}

/// One notification: its words, its buttons and its cue. The app posts it as it is.
public struct Notice: Sendable, Equatable {
    public var kind: NoticeKind
    /// The event that this notice is about: the kind and the session id.
    /// One event gets one banner. An empty id means that the event has no name: see `NoticeGate`.
    public var eventID: String
    public var title: String
    public var body: String
    public var actions: [NoticeAction]
    /// The cue that goes with the notice. The banner itself is silent.
    public var cue: Cue?
    /// The session id.
    public var session: String?

    public init(kind: NoticeKind, eventID: String, title: String, body: String,
                actions: [NoticeAction] = [], cue: Cue? = nil, session: String? = nil) {
        self.kind = kind
        self.eventID = eventID
        self.title = title
        self.body = body
        self.actions = actions
        self.cue = cue
        self.session = session
    }

    /// The notice as one line, for the toast and for the accessibility text:
    /// "Recording · Q4 forecast review".
    public var line: String {
        if body.isEmpty { return title }
        let joint = kind == .agentFinished ? ": " : " · "
        return title + joint + body
    }
}

/// The makers of the notices. All the words of a notification are here.
public enum Notices {
    /// "Recording · Q4 forecast review". A session with no title gives "Recording · New session".
    ///
    /// `afterCrash` is true when a crash ended the session just before. The
    /// body then says that the two can be combined at the stop.
    public static func recordingStarted(title: String?, session: String, afterCrash: Bool = false) -> Notice {
        let name = clean(title ?? "")
        var body = name.isEmpty ? "New session" : name
        if afterCrash { body += ". The last session crashed: you can combine the two when you stop." }
        return Notice(kind: .recordingStarted, eventID: eventID(.recordingStarted, session),
                      title: "Recording", body: body, actions: afterCrash ? [.learnMore] : [], cue: .start, session: session)
    }

    /// "Recovered after a crash · 12 min, 2 moments saved" with Open and Learn More.
    /// Annotate repaired the session at launch. It takes the place of "Saved".
    public static func recovered(durationMs: Int64, moments: Int, session: String) -> Notice {
        var parts = [duration(durationMs)]
        if moments > 0 { parts.append(count(moments, "moment")) }
        return Notice(kind: .recordingEnded, eventID: eventID(.recordingEnded, session),
                      title: "Recovered after a crash", body: parts.joined(separator: ", ") + " saved",
                      actions: [.open, .learnMore], cue: .stop, session: session)
    }

    /// "Saved · 32 min, 4 moments". A recording with no moment gives "Saved · 32 min".
    ///
    /// `afterCrash` is true when a crash ended the session just before. The
    /// notice then offers Combine: "Saved · 32 min. Combine with the session that crashed?"
    public static func recordingEnded(durationMs: Int64, moments: Int, session: String, afterCrash: Bool = false) -> Notice {
        var parts = [duration(durationMs)]
        if moments > 0 { parts.append(count(moments, "moment")) }
        var body = parts.joined(separator: ", ")
        if afterCrash { body += ". Combine with the session that crashed?" }
        return Notice(kind: .recordingEnded, eventID: eventID(.recordingEnded, session),
                      title: "Saved", body: body,
                      actions: afterCrash ? [.combine, .open] : [.open, .showInFinder], cue: .stop, session: session)
    }

    /// "Transcript ready · 3 new words" with the action Review and the cue for new words.
    /// With no new word, the body is "No new words", the action is Open, and there is no cue.
    public static func transcriptReady(newWords: Int, session: String) -> Notice {
        let some = newWords > 0
        let body: String = some ? count(newWords, "new word") : "No new words"
        let action: NoticeAction = some ? .review : .open
        let cue: Cue? = some ? .newWords : nil
        return Notice(kind: .transcriptReady, eventID: eventID(.transcriptReady, session),
                      title: "Transcript ready", body: body, actions: [action], cue: cue, session: session)
    }

    /// "Synced · 3 sessions". This kind is off until the person switches it on.
    /// `event` names one sync run, for the rule of one banner for each event. With no name, the gate lets each one through.
    public static func syncDone(sessions: Int, event: String? = nil) -> Notice {
        Notice(kind: .syncDone, eventID: eventID(.syncDone, event),
               title: "Synced", body: sessions > 0 ? count(sessions, "session") : "Up to date")
    }

    /// "Sync failed · Google Drive is full." with the cue for a problem.
    /// The event is the session. With no session, `event` can name the failure.
    public static func syncFailed(reason: String, session: String?, event: String? = nil) -> Notice {
        Notice(kind: .syncFailed, eventID: eventID(.syncFailed, session ?? event),
               title: "Sync failed", body: clean(reason), cue: .error, session: session)
    }

    /// "Claude Code finished: 4 items, 1 open question". A count of zero is left out.
    public static func agentFinished(agent: String, items: Int, openQuestions: Int, session: String) -> Notice {
        let name = clean(agent)
        var parts: [String] = []
        if items > 0 { parts.append(count(items, "item")) }
        if openQuestions > 0 { parts.append(count(openQuestions, "open question")) }
        return Notice(kind: .agentFinished, eventID: eventID(.agentFinished, session),
                      title: "\(name.isEmpty ? "The agent" : name) finished", body: parts.joined(separator: ", "),
                      session: session)
    }

    /// "New words · Rummage, kubectl, Dana Ruiz" with Review and the cue for new words.
    /// More than 3 end with "and 2 more". The same words in another order are the same event.
    public static func newWords(_ words: [String]) -> Notice {
        let clean = words.map(clean).filter { !$0.isEmpty }
        let shown = clean.prefix(3).joined(separator: ", ")
        let more = clean.count > 3 ? " and \(clean.count - 3) more" : ""
        let name = clean.map { $0.lowercased() }.sorted().joined(separator: "|")
        return Notice(kind: .newWords, eventID: eventID(.newWords, name), title: "New words", body: shown + more,
                      actions: [.review], cue: clean.isEmpty ? nil : .newWords)
    }

    /// A length of time in words: "45 s", "32 min", "1 h 5 min". Less than 1 s gives "1 s".
    /// The parts of a minute and of a second are dropped, not rounded up.
    public static func duration(_ ms: Int64) -> String {
        let seconds = max(1, ms / 1_000)
        if seconds < 60 { return "\(seconds) s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    // MARK: Words

    /// "1 moment", "4 moments". The plural adds an s.
    static func count(_ number: Int, _ noun: String) -> String {
        number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }

    /// The kind and the name of the event, or an empty id for an event with no name.
    static func eventID(_ kind: NoticeKind, _ name: String?) -> String {
        guard let name, !name.isEmpty else { return "" }
        return "\(kind.rawValue):\(name)"
    }

    /// One line with no space at the ends.
    static func clean(_ text: String) -> String {
        let oneLine = text.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
        return oneLine.trimmingCharacters(in: .whitespaces)
    }
}
