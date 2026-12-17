import Foundation

/// How far an agent is with the demo: five checks that light up one by one.
///
/// Each check is a fact in the files of the demo, never the wording of an
/// answer. A check that is not true yet is not a failure: it waits.
public struct DemoProgress: Sendable, Equatable {
    public enum Check: String, CaseIterable, Sendable, Codable {
        /// An agent opened the demo through the Annotate tools.
        case read
        /// The agent got the screenshot of each moment, or wrote an action item for each.
        case screens
        /// "cube cuddle" is corrected to `kubectl`, in the transcript or in the dictionary.
        case misheard
        /// The summary is set.
        case summary
        /// The work says what the sticky note says. Those words are in the picture only.
        case stickyNote = "sticky_note"

        public var title: String {
            switch self {
            case .read: return "Read the meeting"
            case .screens: return "Looked at the screens"
            case .misheard: return "Caught the misheard word"
            case .summary: return "Wrote a summary"
            case .stickyNote: return "Read the sticky note"
            }
        }
    }

    /// The checks that are true, in the order of `Check.allCases`.
    public var done: [Check] = []
    /// The name of the agent that last read or wrote the demo, for example `claude-code`.
    public var agent: String?
    /// How many of the 4 screenshots went to an agent.
    public var screensSeen = 0
    /// How many of the 4 moments have an action item.
    public var momentsWithItems = 0
    public var items = 0

    public var isComplete: Bool { done.count == Check.allCases.count }
    /// The first check that waits.
    public var next: Check? { Check.allCases.first { !done.contains($0) } }
    public func has(_ check: Check) -> Bool { done.contains(check) }
}

public enum DemoChecks {
    /// The words of the sticky note that count. They are in no text file of the demo.
    /// The word "sticky" alone does not count: the prompt has it.
    static let noteWords = ["do not move", "don't move", "dont move", "don\u{2019}t move", "not to move", "never move", "not move taco"]

    /// Reads the files of the demo and gives the state of the five checks.
    public static func progress(folder: URL, dictionary: DictionaryStore?, activity: AgentActivityLog?,
                                answer: String? = nil) -> DemoProgress {
        guard let session = try? AgentSession(folder: folder) else { return DemoProgress() }
        let hasWork = FileManager.default.fileExists(atPath: WorkStore.url(folder).path)
        // A run that Annotate started writes to a dictionary of its own. A connected agent writes to the real one.
        let stores = dictionary.map { [$0, DemoSession.runDictionary(beside: $0)] } ?? []
        let term = stores.lazy.filter { FileManager.default.fileExists(atPath: $0.url.path) }
            .compactMap { $0.load().term(DemoMeeting.meant) }.first { learned($0) }
        var dictionaryWithTerm: SmartDictionary?
        if let term {
            dictionaryWithTerm = SmartDictionary()
            dictionaryWithTerm?.terms = [term]
        }
        return progress(manifest: session.manifest, transcript: session.transcript, work: hasWork ? WorkStore.load(session) : nil,
                        dictionary: dictionaryWithTerm, activity: activity?.load().sessions[session.manifest.id], answer: answer)
    }

    /// True when the term for `kubectl` came from the demo, or has the heard form of the demo.
    static func learned(_ term: DictionaryTerm) -> Bool {
        term.state != .ignored && (term.demo == true || term.soundsLike.contains(DemoMeeting.heard))
    }

    /// The state of the five checks. Pure: the same input gives the same output.
    /// - Parameter answer: the last text of the agent, when Annotate started the run and has it.
    public static func progress(manifest: SessionManifest, transcript: [TranscriptSegment], work: SessionWork?,
                                dictionary: SmartDictionary?, activity: AgentActivity.Session?, answer: String? = nil) -> DemoProgress {
        var p = DemoProgress()
        let latest = [activity?.lastWrite, activity?.lastRead].compactMap { $0 }.max { $0.at < $1.at }
        p.agent = latest?.client ?? work?.summary?.by ?? work?.items.last?.createdBy
        p.items = work?.items.count ?? 0

        let wrote = work.map { !$0.items.isEmpty || $0.summary != nil || !$0.log.isEmpty } ?? false
        if activity?.lastRead != nil || activity?.lastWrite != nil || wrote { p.done.append(.read) }

        let moments = manifest.moments
        let seen = Set(activity?.images ?? [])
        p.screensSeen = moments.filter { seen.contains($0.id) }.count
        p.momentsWithItems = moments.filter { m in
            (work?.items ?? []).contains { item in
                item.moment == m.id
                    || (item.at >= m.startedAt.advanced(byMilliseconds: -8_000) && item.at <= m.endedAt.advanced(byMilliseconds: 8_000))
            }
        }.count
        if !moments.isEmpty, p.screensSeen == moments.count || p.momentsWithItems == moments.count { p.done.append(.screens) }

        let meant = DemoMeeting.meant.lowercased(), heard = DemoMeeting.heard
        let line = transcript.first { ($0.originalText ?? $0.text).lowercased().contains(heard) || $0.offsetMs == DemoMeeting.heardLineMs }
        let fixedLine = line.map { $0.text.lowercased().contains(meant) } ?? false
        if fixedLine || dictionary?.term(DemoMeeting.meant).map(learned) == true { p.done.append(.misheard) }

        if let text = work?.summary?.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { p.done.append(.summary) }

        var written = [work?.summary?.text ?? "", answer ?? ""]
        for item in work?.items ?? [] { written += [item.title, item.detail ?? ""] + item.notes.map(\.text) }
        written += (work?.log ?? []).map(\.text)
        let all = written.joined(separator: "\n").lowercased()
        if noteWords.contains(where: all.contains) { p.done.append(.stickyNote) }
        return p
    }
}
