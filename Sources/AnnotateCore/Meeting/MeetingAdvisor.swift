import Foundation

/// What Annotate does when a meeting starts or ends. `AnnotateSettings.meetingRecording`.
public enum MeetingRecordingPolicy: String, Codable, Sendable, CaseIterable {
    /// Do not watch for meetings.
    case off
    /// Show an offer to record. One click starts the recording.
    case offer
    /// Start recording at once, and stop when the call ends.
    case auto
}

/// A step that the app takes for a meeting event.
public enum MeetingAction: Sendable, Equatable {
    /// Show "Record <title>?" with a Record button.
    case offerRecording(MeetingInfo)
    case startRecording(MeetingInfo)
    /// Store the meeting facts in the running session (`SessionStore.setMeeting`).
    case attach(MeetingInfo)
    /// The call ended and a recording runs. Show "Stop recording?".
    case offerStop(MeetingInfo)
    case stopRecording(MeetingInfo)
    /// Look up the calendar event and attach its title and invitees.
    case lookUpCalendar(MeetingInfo)
}

/// Maps a meeting event and the app state to actions. Pure, so the rules
/// have tests and the app only carries them out.
public enum MeetingAdvisor {
    /// - Parameters:
    ///   - isRecording: a recording runs now.
    ///   - startedForThisMeeting: the running recording began from a meeting
    ///     offer or from `auto`, for this meeting. A recording that the
    ///     person started by hand is never stopped for them.
    public static func actions(for event: MeetingEvent, policy: MeetingRecordingPolicy,
                               isRecording: Bool, startedForThisMeeting: Bool) -> [MeetingAction] {
        guard policy != .off else { return [] }
        let m = event.meeting
        switch event.kind {
        case .started:
            var out: [MeetingAction] = [.lookUpCalendar(m)]
            if isRecording {
                out.append(.attach(m))
            } else {
                out.append(policy == .auto ? .startRecording(m) : .offerRecording(m))
            }
            return out
        case .updated:
            return isRecording ? [.attach(m)] : []
        case .ended:
            guard isRecording else { return [] }
            var out: [MeetingAction] = [.attach(m)]
            if startedForThisMeeting { out.append(policy == .auto ? .stopRecording(m) : .offerStop(m)) }
            return out
        }
    }

    /// The session title for a meeting: its title, else the provider and code.
    public static func sessionTitle(for meeting: MeetingInfo) -> String {
        if let t = meeting.title, !t.isEmpty { return t }
        if let c = meeting.code { return "\(meeting.providerName) \(c)" }
        return meeting.providerName
    }
}
