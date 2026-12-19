import Foundation

/// Feeds the dictionary from a session.
///
/// Agent work is the strongest signal. What an agent writes into `work.json`
/// (the summary, action items, notes, the work log) counts as checked: the
/// agent saw the screenshots, and it knows that the transcript can be wrong.
/// Every name-like word of that text is active at once. When such a word
/// sounds like words of the transcript near the same time, those words are
/// kept as its heard form, so that the next recognition gets it right.
public enum DictionaryLearner {
    /// The transcript lines within this time of an action item are searched for a heard form.
    static let windowMs: Int64 = 45_000

    /// Learns from the work of agents in the session. Returns the terms that are new or changed.
    /// Safe to call after each write: a session counts once for each term.
    @discardableResult
    public static func learnFromWork(_ s: AgentSession, work: SessionWork? = nil, in store: DictionaryStore,
                                     isKnownWord: ((String) -> Bool)? = nil, now: UTCStamp = .now()) throws -> [DictionaryTerm] {
        let found = observations(work: work ?? WorkStore.load(s), session: s, isKnownWord: isKnownWord)
        guard !found.isEmpty else { return [] }
        return try store.update { d in found.compactMap { d.observe($0, now: now) } }
    }

    /// Learns the people and the screens of a session: people are active at
    /// once, a window title is a candidate until a second session shows it.
    @discardableResult
    public static func learnFromSession(_ s: AgentSession, in store: DictionaryStore, now: UTCStamp = .now()) throws -> [DictionaryTerm] {
        let found = observations(session: s)
        guard !found.isEmpty else { return [] }
        return try store.update { d in found.compactMap { d.observe($0, now: now) } }
    }

    /// Learns from text that was read from the screen of a session, for example by Vision.
    @discardableResult
    public static func learnFromScreenText(_ text: String, session: AgentSession, in store: DictionaryStore,
                                           isKnownWord: ((String) -> Bool)? = nil, now: UTCStamp = .now()) throws -> [DictionaryTerm] {
        guard session.manifest.demo != true else { return [] }
        let found = TermExtractor.names(in: text, people: people(session), isKnownWord: isKnownWord).map {
            SmartDictionary.Observation(text: $0.text, kind: $0.kind, source: .onScreen, session: session.manifest.id,
                                        evidence: .init(session: session.manifest.id))
        }
        guard !found.isEmpty else { return [] }
        return try store.update { d in found.compactMap { d.observe($0, now: now) } }
    }

    /// A word below this confidence of the recognizer is unsure.
    public static let unsureBelow: Float = 0.5

    /// Learns from words that the recognizer was not sure about. Only a name-like word counts
    /// (a capital inside, all capitals, a digit, or a word that the lexicon does not know), and
    /// only as a candidate: it becomes a suggestion when a second session or source shows it.
    /// - Parameters:
    ///   - lines: the transcript lines, so that a word is judged in its sentence.
    ///   - unsure: the unsure words, lowercase.
    @discardableResult
    public static func learnFromSpeech(lines: [String], unsure: Set<String>, session id: String, people: [String] = [],
                                       demo: Bool = false, in store: DictionaryStore, isKnownWord: ((String) -> Bool)? = nil,
                                       now: UTCStamp = .now()) throws -> [DictionaryTerm] {
        guard !demo else { return [] }
        let found = spokenObservations(lines: lines, unsure: unsure, session: id, people: people, isKnownWord: isKnownWord)
        guard !found.isEmpty else { return [] }
        return try store.update { d in found.compactMap { d.observe($0, now: now) } }
    }

    static func spokenObservations(lines: [String], unsure: Set<String>, session id: String, people: [String],
                                   isKnownWord: ((String) -> Bool)?) -> [SmartDictionary.Observation] {
        guard !unsure.isEmpty else { return [] }
        let names = Set(people.flatMap { $0.lowercased().split(separator: " ").map(String.init) })
        var seen = Set<String>()
        var out: [SmartDictionary.Observation] = []
        for line in lines {
            let words = Set(line.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init))
            guard !words.isDisjoint(with: unsure) else { continue }
            for found in TermExtractor.names(in: line, people: people, isKnownWord: isKnownWord) {
                let parts = found.text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
                // The people of the meeting come in as people already. The recognizer was unsure of this word.
                guard !parts.isEmpty, parts.contains(where: unsure.contains), !parts.allSatisfy(names.contains),
                      seen.insert(SmartDictionary.key(found.text)).inserted else { continue }
                out.append(.init(text: found.text, kind: found.kind, source: .spoken, session: id, evidence: .init(session: id)))
            }
        }
        return out
    }

    // MARK: Observations

    static func people(_ s: AgentSession) -> [String] {
        (s.manifest.meeting?.participants ?? []).filter { $0.isSelf != true }.compactMap(\.name).filter { !$0.isEmpty }
    }

    /// What the work of agents says, as observations with their evidence.
    static func observations(work: SessionWork, session s: AgentSession, isKnownWord: ((String) -> Bool)? = nil)
        -> [SmartDictionary.Observation] {
        struct Unit {
            var text: String
            var item: String
            var moment: String?
            var at: UTCStamp?
            var by: String?
        }
        var units: [Unit] = []
        if let summary = work.summary { units.append(Unit(text: summary.text, item: "summary", by: summary.by)) }
        for item in work.items {
            var parts = [item.title, item.detail, item.screen?.name].compactMap { $0 }
            if let owner = item.owner, !owner.isEmpty { parts.append("Owner is \(owner).") }
            units.append(Unit(text: parts.joined(separator: ".\n"), item: item.id, moment: item.moment, at: item.at, by: item.createdBy))
            for note in item.notes {
                units.append(Unit(text: note.text, item: item.id, moment: item.moment, at: item.at, by: note.by ?? item.createdBy))
            }
        }
        for entry in work.log { units.append(Unit(text: entry.text, item: "log", by: entry.by)) }

        let names = people(s)
        let demo = s.manifest.demo == true
        var out: [SmartDictionary.Observation] = []
        for unit in units {
            for found in TermExtractor.names(in: unit.text, people: names, isKnownWord: isKnownWord) {
                // The title of the session is no new word.
                if let title = s.manifest.title, SmartDictionary.key(title) == SmartDictionary.key(found.text) { continue }
                out.append(.init(text: found.text, kind: found.kind, source: .agent, session: s.manifest.id,
                                 soundsLike: heardForms(of: found.text, near: unit.at, in: s)
                                     .filter { !SmartDictionary.isOrdinarySpeech($0, isKnownWord: isKnownWord) },
                                 evidence: .init(session: s.manifest.id, moment: unit.moment, at: unit.at, item: unit.item, by: unit.by),
                                 demo: demo))
            }
        }
        return out
    }

    /// What the transcript has for a word of an agent. Near the time of an
    /// item, any sound-alike counts. With no time, only a long word is searched
    /// in the whole transcript.
    static func heardForms(of term: String, near at: UTCStamp?, in s: AgentSession) -> [String] {
        if let at {
            let lines = s.transcript(from: at.advanced(byMilliseconds: -windowMs), to: at.advanced(byMilliseconds: windowMs))
            return SoundAlike.heardForms(of: term, in: lines.map(\.text))
        }
        guard Phonetic.key(term).count >= 5 else { return [] }
        return SoundAlike.heardForms(of: term, in: s.transcript.map(\.text))
    }

    /// The people and the screens of the session.
    static func observations(session s: AgentSession) -> [SmartDictionary.Observation] {
        let id = s.manifest.id
        let demo = s.manifest.demo == true
        let names = people(s)
        var out = names.map {
            SmartDictionary.Observation(text: $0, kind: .person, source: .people, session: id, evidence: .init(session: id), demo: demo)
        }
        guard !demo else { return out }
        var seen = Set<String>()
        let screens = (s.manifest.screens ?? []).map(\.screen) + s.manifest.moments.compactMap(\.screen)
        for screen in screens {
            guard let window = screen.window, !window.isEmpty, seen.insert(window).inserted else { continue }
            for found in TermExtractor.names(in: SessionTitle.clean(window), people: names) {
                out.append(.init(text: found.text, kind: found.kind, source: .screen, session: id, evidence: .init(session: id)))
            }
        }
        return out
    }
}
