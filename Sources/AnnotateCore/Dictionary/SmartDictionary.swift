import Foundation

/// Where a dictionary term was seen.
public enum DictionarySource: String, Codable, Sendable, CaseIterable {
    /// The person typed it or accepted it.
    case user
    /// A calendar invitee or a participant of a session.
    case people
    /// A window or page title.
    case screen
    /// Text read from a screenshot.
    case onScreen = "on_screen"
    /// A word that the recognizer was not sure about.
    case spoken
    /// A transcript correction: what was heard, and what was meant.
    case correction
    /// Text that an agent wrote into a session, or a term that an agent added.
    /// The strongest signal: the agent saw the screenshots and the context.
    case agent
    /// The optional AI pass.
    case ai

    /// A term from these sources is active at once. The others must be seen twice.
    public var isTrusted: Bool { self == .user || self == .people || self == .correction || self == .agent }
}

/// Who changes the dictionary. The limits of an agent are in `SmartDictionary`.
public enum DictionaryActor: Sendable, Equatable {
    /// The person, in the app or with the CLI.
    case person
    /// An agent, with the client name of its connection.
    case agent(String?)

    public static let personName = "me"

    public var name: String {
        switch self {
        case .person: return Self.personName
        case .agent(let name): return name.flatMap { $0.isEmpty ? nil : $0 } ?? "agent"
        }
    }

    public var isAgent: Bool { self != .person }
}

/// One word or name that this person's meetings use.
public struct DictionaryTerm: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case person, product, acronym, code, other
    }

    public enum State: String, Codable, Sendable, CaseIterable {
        /// Seen often enough to offer. The person accepts or ignores it.
        case suggested
        /// In use: it goes to the recognizer, to the replace pass and to search.
        case active
        /// Never offered again.
        case ignored
    }

    /// How often one source showed the term.
    public struct Sighting: Codable, Sendable, Equatable {
        public var source: DictionarySource
        public var count: Int
        /// The sessions it was seen in, oldest first, at most 20.
        public var sessions: [String]

        public init(source: DictionarySource, count: Int = 1, sessions: [String] = []) {
            self.source = source
            self.count = count
            self.sessions = sessions
        }
    }

    /// The place a term came from, so that the app can show it and open it.
    public struct Evidence: Codable, Sendable, Equatable {
        /// The session folder name.
        public var session: String?
        public var moment: String?
        public var at: UTCStamp?
        /// An action item id, `summary` or `log`.
        public var item: String?
        /// Who wrote it: `me` or the name of an agent.
        public var by: String?
        public var note: String?

        public init(session: String? = nil, moment: String? = nil, at: UTCStamp? = nil, item: String? = nil,
                    by: String? = nil, note: String? = nil) {
            self.session = session
            self.moment = moment
            self.at = at
            self.item = item
            self.by = by
            self.note = note
        }
    }

    /// The word as it must be written, for example `kubectl` or `Dana Ruiz`.
    public var text: String
    /// What the recognizer wrote for it, lowercase, for example `cube cuddle`.
    public var soundsLike: [String]
    public var kind: Kind
    public var state: State
    /// The person keeps it: it does not fade, and an agent cannot change it.
    public var pinned: Bool
    public var sources: [Sighting]
    public var firstSeen: UTCStamp
    public var lastSeen: UTCStamp
    /// How often the replace pass or a correction used it.
    public var uses: Int
    /// `me`, or the name of the agent that added it. Nil for a term that Annotate learned.
    public var addedBy: String?
    /// Who set it to `ignored`.
    public var ignoredBy: String?
    /// The newest places it came from, at most 8.
    public var evidence: [Evidence]
    /// True for a term of the agent demo. It goes away with the demo.
    public var demo: Bool?

    public var id: String { SmartDictionary.key(text) }

    /// A pinned term, or one the person typed. An agent can add a heard form to it, and no more.
    public var isProtected: Bool { pinned || addedBy == DictionaryActor.personName }

    public init(text: String, soundsLike: [String] = [], kind: Kind = .other, state: State = .active, pinned: Bool = false,
                sources: [Sighting] = [], firstSeen: UTCStamp, lastSeen: UTCStamp? = nil, uses: Int = 0,
                addedBy: String? = nil, ignoredBy: String? = nil, evidence: [Evidence] = [], demo: Bool? = nil) {
        self.text = text
        self.soundsLike = soundsLike
        self.kind = kind
        self.state = state
        self.pinned = pinned
        self.sources = sources
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen ?? firstSeen
        self.uses = uses
        self.addedBy = addedBy
        self.ignoredBy = ignoredBy
        self.evidence = evidence
        self.demo = demo
    }

    // A file from another version can miss a key. Only the text and the first time are needed.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        soundsLike = try c.decodeIfPresent([String].self, forKey: .soundsLike) ?? []
        kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .other
        state = (try? c.decodeIfPresent(State.self, forKey: .state)) ?? .active
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        sources = (try? c.decodeIfPresent([Sighting].self, forKey: .sources)) ?? []
        firstSeen = try c.decode(UTCStamp.self, forKey: .firstSeen)
        lastSeen = try c.decodeIfPresent(UTCStamp.self, forKey: .lastSeen) ?? firstSeen
        uses = try c.decodeIfPresent(Int.self, forKey: .uses) ?? 0
        addedBy = try c.decodeIfPresent(String.self, forKey: .addedBy)
        ignoredBy = try c.decodeIfPresent(String.self, forKey: .ignoredBy)
        evidence = (try? c.decodeIfPresent([Evidence].self, forKey: .evidence)) ?? []
        demo = try c.decodeIfPresent(Bool.self, forKey: .demo)
    }

    /// The term in one line, for a list in a terminal or a tool reply.
    public var line: String {
        var parts = [text, kind.rawValue, state.rawValue + (pinned ? ", pinned" : "")]
        if !soundsLike.isEmpty { parts.append("heard as: " + soundsLike.joined(separator: ", ")) }
        if !sources.isEmpty { parts.append("from " + sourceLine) }
        if uses > 0 { parts.append("used \(uses)") }
        return parts.joined(separator: " · ")
    }

    /// The sources in a short line, for example `agent 2, screen 1`.
    public var sourceLine: String {
        sources.sorted { $0.count != $1.count ? $0.count > $1.count : $0.source.rawValue < $1.source.rawValue }
            .map { "\($0.source.rawValue) \($0.count)" }.joined(separator: ", ")
    }
}

/// Why a change to the dictionary was refused. An agent reads the text as a tool error.
public enum DictionaryFailure: Error, Equatable, CustomStringConvertible {
    case empty
    case tooLong(String)
    case noTerm(String)
    case exists(String)
    case ignoredByPerson(String)
    case protected(String)
    case personOnly(String)
    case unsafeHeardForm(String, why: String)
    case noChange(String)
    case locked

    public var description: String {
        switch self {
        case .empty: return "The term must have a letter or a digit."
        case .tooLong(let t): return "\"\(t.prefix(24))…\" is too long. A term has at most \(SmartDictionary.maxTermLength) characters."
        case .noTerm(let t): return "No term \"\(t)\" in the dictionary. Use read_dictionary."
        case .exists(let t): return "The dictionary already has \"\(t)\". Update that term."
        case .ignoredByPerson(let t):
            return "The person set \"\(t)\" to ignored. An agent cannot bring it back. Tell the person if it matters."
        case .protected(let t):
            return "The person pinned or typed \"\(t)\". An agent can add a sounds_like form to it, and nothing else."
        case .personOnly(let what): return "Only the person can \(what)."
        case .unsafeHeardForm(let form, let why): return "\"\(form)\" cannot be a sounds_like form: \(why)."
        case .noChange(let id): return "No change \(id) to undo."
        case .locked: return "Another writer holds the dictionary. Try again."
        }
    }
}

/// `dictionary.json`: the living list of the words this person's meetings use.
///
/// The rules are here and they are pure, so the tests drive them with no file.
/// `DictionaryStore` reads and writes the file.
///
/// How a term gets in:
/// - A person, an agent, a meeting participant and a transcript correction are
///   trusted: the term is `active` at once.
/// - A window title, text on a screenshot and an unsure spoken word are
///   candidates. A candidate seen in 2 sessions or by 2 sources becomes `suggested`.
/// - A suggested term that nobody used for 60 days goes away. `ignored` never comes back.
///
/// What an agent cannot do: change a term that the person pinned or typed
/// (only add a heard form), bring back a term that the person ignored, pin, or delete.
public struct SmartDictionary: Codable, Sendable, Equatable {
    /// A word below the bar of `suggested`.
    public struct Candidate: Codable, Sendable, Equatable {
        public var text: String
        public var kind: DictionaryTerm.Kind
        public var sources: [DictionaryTerm.Sighting]
        public var firstSeen: UTCStamp
        public var lastSeen: UTCStamp
    }

    /// One change that an agent made, with the term before it, so that the person can undo it.
    public struct Change: Codable, Sendable, Equatable, Identifiable {
        public enum Action: String, Codable, Sendable {
            case added, updated, ignored, corrected
        }

        /// `C1`, `C2`, … in order.
        public var id: String
        public var at: UTCStamp
        public var by: String
        public var action: Action
        /// The term after the change.
        public var term: String
        /// The term before the change. Nil when the change added it.
        public var before: DictionaryTerm?
        public var session: String?
        /// For example `cube cuddle → kubectl`.
        public var note: String?
        public var undone: Bool?
    }

    /// A term with the place it was seen, from a passive source or from agent text.
    public struct Observation: Sendable, Equatable {
        public var text: String
        public var kind: DictionaryTerm.Kind
        public var source: DictionarySource
        public var session: String?
        public var soundsLike: [String]
        public var evidence: DictionaryTerm.Evidence?
        public var demo: Bool

        public init(text: String, kind: DictionaryTerm.Kind = .other, source: DictionarySource, session: String? = nil,
                    soundsLike: [String] = [], evidence: DictionaryTerm.Evidence? = nil, demo: Bool = false) {
            self.text = text
            self.kind = kind
            self.source = source
            self.session = session
            self.soundsLike = soundsLike
            self.evidence = evidence
            self.demo = demo
        }
    }

    /// The fields of a term that `update` can change. Nil leaves a field as it is.
    public struct TermUpdate: Sendable, Equatable {
        public var rename: String?
        public var kind: DictionaryTerm.Kind?
        public var addSoundsLike: [String] = []
        public var removeSoundsLike: [String] = []
        public var state: DictionaryTerm.State?
        public var pinned: Bool?
        public var evidence: DictionaryTerm.Evidence?
        public init() {}

        /// True when the update asks for more than a heard form.
        var changesMoreThanHeardForms: Bool {
            rename != nil || kind != nil || !removeSoundsLike.isEmpty || state != nil || pinned != nil
        }
    }

    public static let fileName = "dictionary.json"
    public static let maxTermLength = 80
    /// The recognizer gets at most this many terms, so that the vocabulary stays effective.
    public static let vocabularyCap = 500
    public static let fadeDays = 60
    static let maxCandidates = 2_000
    static let maxChanges = 200
    static let maxEvidence = 8
    static let maxHeardForms = 12

    public var schemaVersion = 1
    public var terms: [DictionaryTerm] = []
    public var candidates: [Candidate] = []
    public var changes: [Change] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        terms = try c.decodeIfPresent([DictionaryTerm].self, forKey: .terms) ?? []
        candidates = (try? c.decodeIfPresent([Candidate].self, forKey: .candidates)) ?? []
        changes = (try? c.decodeIfPresent([Change].self, forKey: .changes)) ?? []
    }

    // MARK: Text rules

    /// The identity of a term: no case, no accents, single spaces.
    public static func key(_ text: String) -> String {
        SearchQuery.fold(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The term as it is stored: no quotes or backticks around it, single spaces.
    static func clean(_ text: String) throws -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = t.first, let last = t.last, t.count >= 2, "`\"'“”‘’*".contains(first), "`\"'“”‘’*".contains(last) {
            t = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        t = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard t.contains(where: { $0.isLetter || $0.isNumber }) else { throw DictionaryFailure.empty }
        guard t.count <= maxTermLength else { throw DictionaryFailure.tooLong(t) }
        return t
    }

    /// Words so common that a replace of them would damage every transcript.
    static let commonWords: Set<String> = [
        "a", "about", "after", "again", "all", "also", "am", "an", "and", "any", "are", "as", "at", "be", "because", "been",
        "before", "but", "by", "can", "could", "did", "do", "does", "done", "down", "each", "for", "from", "get", "go",
        "going", "good", "got", "had", "has", "have", "he", "her", "here", "him", "his", "how", "i", "if", "in", "into", "is",
        "it", "its", "just", "know", "like", "make", "me", "more", "most", "my", "need", "new", "no", "not", "now", "of", "off",
        "ok", "okay", "on", "one", "only", "or", "other", "our", "out", "over", "right", "say", "see", "she", "so", "some",
        "than", "that", "the", "their", "them", "then", "there", "these", "they", "thing", "think", "this", "those", "time",
        "to", "too", "two", "up", "us", "use", "very", "want", "was", "way", "we", "well", "were", "what", "when", "where",
        "which", "who", "why", "will", "with", "would", "yeah", "yes", "you", "your",
    ]

    /// The word without a contraction: `can't` → `can`, `it's` → `it`.
    static func stem(_ word: String) -> String {
        guard let cut = word.firstIndex(where: { $0 == "'" || $0 == "’" }), cut != word.startIndex else { return word }
        return String(word[..<cut])
    }

    /// True when a heard form is ordinary speech, so that a replace everywhere would change correct text.
    ///
    /// - One word: a common word, or a word that the lexicon knows (`slot` for "slop").
    /// - Several words: each is a common or known word, and at least half are common words
    ///   (`any sort`, `if anything`, `you know it's`). A rare pair of known words such as
    ///   `cube cuddle` for "kubectl" stays allowed.
    ///
    /// Without a lexicon, only common words count as known.
    public static func isOrdinarySpeech(_ form: String, isKnownWord: ((String) -> Bool)? = nil) -> Bool {
        let words = key(form).split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" })
            .map { stem(String($0)) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return false }
        let common = words.filter { commonWords.contains($0) }.count
        let known = words.allSatisfy { commonWords.contains($0) || isKnownWord?($0) == true }
        if words.count == 1 { return known }
        return known && common * 2 >= words.count
    }

    /// True when the recognizer wrote an acronym on purpose: two or more capitals and no lowercase
    /// letter but a plural `s` (`ICPs`, `API`, `CRMs`). Such a place is a real word, not a mishearing.
    public static func isAcronym(_ written: String) -> Bool {
        var letters = written.filter(\.isLetter)
        if letters.count > 2, letters.last == "s" { letters.removeLast() }
        return letters.count >= 2 && letters.allSatisfy(\.isUppercase)
    }

    /// A heard form as it is stored: lowercase, single spaces. Throws for a form that is not safe to replace.
    ///
    /// - Parameter isKnownWord: a lexicon. With it, a form of ordinary speech is refused too
    ///   (see `isOrdinarySpeech`). Agents pass it. A person can still add any form.
    func cleanHeard(_ form: String, for term: String, isKnownWord: ((String) -> Bool)? = nil) throws -> String {
        let heard = Self.key(form.trimmingCharacters(in: CharacterSet(charactersIn: "`\"'“”‘’*").union(.whitespacesAndNewlines)))
        let letters = heard.filter { $0.isLetter || $0.isNumber }.count
        guard letters >= 3 else { throw DictionaryFailure.unsafeHeardForm(form, why: "it has fewer than 3 letters") }
        guard heard.count <= Self.maxTermLength else { throw DictionaryFailure.unsafeHeardForm(form, why: "it is too long") }
        guard heard != Self.key(term) else { throw DictionaryFailure.unsafeHeardForm(form, why: "it is the term itself") }
        let words = heard.split(separator: " ").map(String.init)
        if words.allSatisfy({ Self.commonWords.contains($0) }) {
            throw DictionaryFailure.unsafeHeardForm(form, why: "it has only common words, and a replace would change correct text")
        }
        if let isKnownWord, Self.isOrdinarySpeech(heard, isKnownWord: isKnownWord) {
            throw DictionaryFailure.unsafeHeardForm(form, why: "it is ordinary speech, and a replace would change correct text")
        }
        if let other = terms.first(where: { $0.id == heard && $0.state != .ignored && $0.id != Self.key(term) }) {
            throw DictionaryFailure.unsafeHeardForm(form, why: "\"\(other.text)\" is a term of the dictionary")
        }
        return heard
    }

    // MARK: Queries

    public func index(of text: String) -> Int? {
        let k = Self.key(text)
        return terms.firstIndex { $0.id == k }
    }

    public func term(_ text: String) -> DictionaryTerm? { index(of: text).map { terms[$0] } }

    /// Terms by state, kind and text, in the order of the list: pinned, then the newest.
    public func filter(state: DictionaryTerm.State? = nil, kind: DictionaryTerm.Kind? = nil, text: String? = nil) -> [DictionaryTerm] {
        let needle = text.map(Self.key).flatMap { $0.isEmpty ? nil : $0 }
        return terms.filter { t in
            (state.map { t.state == $0 } ?? true) && (kind.map { t.kind == $0 } ?? true)
                && (needle.map { n in t.id.contains(n) || t.soundsLike.contains { $0.contains(n) } } ?? true)
        }.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            if $0.lastSeen != $1.lastSeen { return $0.lastSeen > $1.lastSeen }
            return $0.id < $1.id
        }
    }

    /// The terms for the recognizer: active, the pinned and the most used first, at most `limit`.
    public func vocabulary(limit: Int = SmartDictionary.vocabularyCap) -> [DictionaryTerm] {
        Array(terms.filter { $0.state == .active }.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            if $0.uses != $1.uses { return $0.uses > $1.uses }
            if $0.lastSeen != $1.lastSeen { return $0.lastSeen > $1.lastSeen }
            return $0.id < $1.id
        }.prefix(max(0, limit)))
    }

    /// Each heard form with its term, the longest form first, so that
    /// `cube cuddle rollout` wins over `cube cuddle`.
    public func heardForms() -> [(heard: String, term: DictionaryTerm)] {
        // Plain steps with named types: one chained expression took the compiler 4 s to check.
        var forms: [(heard: String, term: DictionaryTerm)] = []
        for term in terms where term.state == .active {
            for heard in term.soundsLike { forms.append((heard: heard, term: term)) }
        }
        forms.sort { (a: (heard: String, term: DictionaryTerm), b: (heard: String, term: DictionaryTerm)) -> Bool in
            if a.heard.count != b.heard.count { return a.heard.count > b.heard.count }
            return a.heard < b.heard
        }
        return forms
    }

    /// The active terms that a text has, as the term or as a heard form.
    public func terms(in text: String) -> [DictionaryTerm] {
        let folded = SearchQuery.fold(text)
        return terms.filter { t in
            t.state == .active && ([t.text] + t.soundsLike).contains { WordMatch.contains($0, in: folded, folded: true) }
        }
    }

    /// Terms that came in at or after `since`, the newest first. For "3 new words".
    public func newTerms(since: UTCStamp) -> [DictionaryTerm] {
        terms.filter { $0.state != .ignored && $0.firstSeen >= since }.sorted { $0.firstSeen > $1.firstSeen }
    }

    /// The changes of agents that are not undone, the newest first.
    public var agentChanges: [Change] { changes.filter { $0.undone != true }.reversed() }

    // MARK: Changes by a person or an agent

    /// Adds a term, or strengthens the one that exists. It is active at once.
    @discardableResult
    public mutating func add(_ text: String, kind: DictionaryTerm.Kind? = nil, soundsLike: [String] = [],
                             evidence: DictionaryTerm.Evidence? = nil, by actor: DictionaryActor, demo: Bool = false,
                             isKnownWord: ((String) -> Bool)? = nil, now: UTCStamp) throws -> DictionaryTerm {
        let clean = try Self.clean(text)
        let lexicon = actor.isAgent ? isKnownWord : nil
        let heard = try soundsLike.map { try cleanHeard($0, for: clean, isKnownWord: lexicon) }
        let source: DictionarySource = actor.isAgent ? .agent : .user
        var proof = evidence
        if proof != nil, proof?.by == nil { proof?.by = actor.name }

        if let i = index(of: clean) {
            let before = terms[i]
            var t = before
            if t.state == .ignored {
                if actor.isAgent, t.ignoredBy == nil || t.ignoredBy == DictionaryActor.personName {
                    throw DictionaryFailure.ignoredByPerson(t.text)
                }
                t.ignoredBy = nil
            }
            t.state = .active
            if let kind, !(actor.isAgent && t.isProtected), t.kind == .other || !actor.isAgent { t.kind = kind }
            if !actor.isAgent {
                t.text = clean
                t.addedBy = DictionaryActor.personName
            }
            Self.merge(heard: heard, into: &t)
            Self.sight(&t.sources, source, session: proof?.session)
            Self.attach(proof, to: &t)
            t.lastSeen = max(t.lastSeen, now)
            terms[i] = t
            if actor.isAgent, t != before { record(.updated, term: t, before: before, by: actor, session: proof?.session, now: now) }
            return t
        }

        var t = DictionaryTerm(text: clean, soundsLike: [], kind: kind ?? .other, state: .active, firstSeen: now,
                               addedBy: actor.name, demo: demo ? true : nil)
        Self.merge(heard: heard, into: &t)
        Self.sight(&t.sources, source, session: proof?.session)
        Self.attach(proof, to: &t)
        terms.append(t)
        candidates.removeAll { Self.key($0.text) == t.id }
        if actor.isAgent { record(.added, term: t, before: nil, by: actor, session: proof?.session, now: now) }
        return t
    }

    /// Changes a term. See the type comment for what an agent cannot do.
    @discardableResult
    public mutating func update(_ text: String, _ u: TermUpdate, by actor: DictionaryActor,
                                isKnownWord: ((String) -> Bool)? = nil, now: UTCStamp) throws -> DictionaryTerm {
        guard let i = index(of: text) else { throw DictionaryFailure.noTerm(text) }
        let before = terms[i]
        var t = before
        if actor.isAgent {
            if u.pinned != nil { throw DictionaryFailure.personOnly("pin a term") }
            if t.state == .ignored, t.ignoredBy == nil || t.ignoredBy == DictionaryActor.personName,
               u.state != nil, u.state != .ignored {
                throw DictionaryFailure.ignoredByPerson(t.text)
            }
            if t.isProtected, u.changesMoreThanHeardForms { throw DictionaryFailure.protected(t.text) }
        }
        if let rename = u.rename {
            let name = try Self.clean(rename)
            if let j = index(of: name), j != i { throw DictionaryFailure.exists(terms[j].text) }
            t.text = name
            t.soundsLike.removeAll { $0 == Self.key(name) }
        }
        if let kind = u.kind { t.kind = kind }
        let add = try u.addSoundsLike.map { try cleanHeard($0, for: t.text, isKnownWord: actor.isAgent ? isKnownWord : nil) }
        Self.merge(heard: add, into: &t)
        let remove = Set(u.removeSoundsLike.map(Self.key))
        t.soundsLike.removeAll { remove.contains($0) }
        if let state = u.state, state != t.state {
            t.state = state
            t.ignoredBy = state == .ignored ? actor.name : nil
        }
        if let pinned = u.pinned { t.pinned = pinned }
        var proof = u.evidence
        if proof != nil, proof?.by == nil { proof?.by = actor.name }
        Self.attach(proof, to: &t)
        if t != before { t.lastSeen = max(t.lastSeen, now) }
        terms[i] = t
        if actor.isAgent, t != before {
            record(t.state == .ignored && before.state != .ignored ? .ignored : .updated, term: t, before: before, by: actor,
                   session: proof?.session, now: now)
        }
        return t
    }

    /// Deletes a term. Only the person can.
    @discardableResult
    public mutating func remove(_ text: String, by actor: DictionaryActor) throws -> DictionaryTerm {
        guard !actor.isAgent else { throw DictionaryFailure.personOnly("delete a term. An agent can set it to ignored") }
        guard let i = index(of: text) else { throw DictionaryFailure.noTerm(text) }
        return terms.remove(at: i)
    }

    /// Puts a term back to what it was before a change of an agent.
    @discardableResult
    public mutating func undo(change id: String) throws -> Change {
        guard let c = changes.firstIndex(where: { $0.id.lowercased() == id.lowercased() && $0.undone != true }) else {
            throw DictionaryFailure.noChange(id)
        }
        let change = changes[c]
        let current = index(of: change.term)
        if let before = change.before {
            // A rename changed the text: the term of today goes, the term of before comes back.
            if let current { terms[current] = before } else if index(of: before.text) == nil { terms.append(before) }
        } else if let current {
            terms.remove(at: current)
        }
        changes[c].undone = true
        return changes[c]
    }

    /// Notes that the replace pass or a correction used a term.
    public mutating func markUsed(_ text: String, times: Int = 1, now: UTCStamp) {
        guard let i = index(of: text), times > 0 else { return }
        terms[i].uses += times
        terms[i].lastSeen = max(terms[i].lastSeen, now)
    }

    /// Records a transcript correction of an agent in the list of agent changes.
    public mutating func recordCorrection(from: String, to: String, term: String, by actor: DictionaryActor, session: String?,
                                          now: UTCStamp) {
        guard actor.isAgent, let t = self.term(term) else { return }
        record(.corrected, term: t, before: t, by: actor, session: session, note: "\(from) → \(to)", now: now)
    }

    // MARK: Learning

    /// Takes in a sighting. Returns the term when the sighting made it or changed its state.
    @discardableResult
    public mutating func observe(_ o: Observation, now: UTCStamp) -> DictionaryTerm? {
        guard let clean = try? Self.clean(o.text) else { return nil }
        let k = Self.key(clean)
        if let i = terms.firstIndex(where: { $0.id == k }) {
            var t = terms[i]
            guard t.state != .ignored else { return nil }
            let before = t
            let counted = Self.sight(&t.sources, o.source, session: o.session)
            if o.source.isTrusted { t.state = .active }
            if t.kind == .other, o.kind != .other, !t.isProtected { t.kind = o.kind }
            Self.merge(heard: o.soundsLike.compactMap { try? cleanHeard($0, for: t.text) }, into: &t)
            Self.attach(o.evidence, to: &t)
            if counted { t.lastSeen = max(t.lastSeen, now) }
            terms[i] = t
            if o.source == .agent, t.soundsLike != before.soundsLike || t.state != before.state {
                record(.updated, term: t, before: before, by: .agent(o.evidence?.by), session: o.session, now: now)
            }
            return t.state != before.state || t.soundsLike != before.soundsLike ? t : nil
        }

        if o.source.isTrusted {
            var t = DictionaryTerm(text: clean, kind: o.kind, state: .active, firstSeen: now,
                                   addedBy: o.source == .agent ? DictionaryActor.agent(o.evidence?.by).name : nil,
                                   demo: o.demo ? true : nil)
            Self.merge(heard: o.soundsLike.compactMap { try? cleanHeard($0, for: clean) }, into: &t)
            Self.sight(&t.sources, o.source, session: o.session)
            Self.attach(o.evidence, to: &t)
            terms.append(t)
            candidates.removeAll { Self.key($0.text) == k }
            if o.source == .agent { record(.added, term: t, before: nil, by: .agent(o.evidence?.by), session: o.session, now: now) }
            return t
        }

        // A demo teaches only through its agent. Its screens are not the person's words.
        guard !o.demo else { return nil }
        var c = candidates.first { Self.key($0.text) == k }
            ?? Candidate(text: clean, kind: o.kind, sources: [], firstSeen: now, lastSeen: now)
        candidates.removeAll { Self.key($0.text) == k }
        if Self.sight(&c.sources, o.source, session: o.session) { c.lastSeen = max(c.lastSeen, now) }
        if c.kind == .other { c.kind = o.kind }
        let sessions = Set(c.sources.flatMap(\.sessions))
        if sessions.count >= 2 || c.sources.count >= 2 {
            var t = DictionaryTerm(text: c.text, kind: c.kind, state: .suggested, sources: c.sources, firstSeen: c.firstSeen,
                                   lastSeen: c.lastSeen)
            Self.attach(o.evidence, to: &t)
            terms.append(t)
            return t
        }
        candidates.append(c)
        if candidates.count > Self.maxCandidates {
            candidates.sort { $0.lastSeen < $1.lastSeen }
            candidates.removeFirst(candidates.count - Self.maxCandidates)
        }
        return nil
    }

    /// Takes a term that the AI pass found and that was checked against the screen text.
    ///
    /// A new term is suggested at once, with its heard forms: the person accepts it or ignores it.
    /// A heard form never goes to an active term this way. There it would change the next
    /// transcript with no check by a person. Returns the term when it is new or got a heard form.
    @discardableResult
    public mutating func suggest(_ o: Observation, now: UTCStamp) -> DictionaryTerm? {
        guard let clean = try? Self.clean(o.text) else { return nil }
        let k = Self.key(clean)
        if let i = terms.firstIndex(where: { $0.id == k }) {
            var t = terms[i]
            guard t.state != .ignored else { return nil }
            let before = t
            if Self.sight(&t.sources, o.source, session: o.session) { t.lastSeen = max(t.lastSeen, now) }
            if t.state == .suggested {
                if t.kind == .other, o.kind != .other { t.kind = o.kind }
                Self.merge(heard: o.soundsLike.compactMap { try? cleanHeard($0, for: t.text) }, into: &t)
            }
            Self.attach(o.evidence, to: &t)
            terms[i] = t
            return t.soundsLike != before.soundsLike ? t : nil
        }
        guard !o.demo else { return nil }
        var t = DictionaryTerm(text: clean, kind: o.kind, state: .suggested, firstSeen: now)
        Self.merge(heard: o.soundsLike.compactMap { try? cleanHeard($0, for: clean) }, into: &t)
        _ = Self.sight(&t.sources, o.source, session: o.session)
        Self.attach(o.evidence, to: &t)
        terms.append(t)
        candidates.removeAll { Self.key($0.text) == k }
        return t
    }

    /// Drops what nobody used for 60 days: suggested terms and candidates. Returns the texts.
    @discardableResult
    public mutating func fade(now: UTCStamp) -> [String] {
        let limit = now.advanced(byMilliseconds: -Int64(Self.fadeDays) * 86_400_000)
        let gone = terms.filter { $0.state == .suggested && !$0.pinned && $0.lastSeen < limit }.map(\.text)
        terms.removeAll { $0.state == .suggested && !$0.pinned && $0.lastSeen < limit }
        candidates.removeAll { $0.lastSeen < limit }
        return gone
    }

    /// Removes what the agent demo taught. Returns the texts.
    @discardableResult
    public mutating func removeDemoTerms() -> [String] {
        let gone = terms.filter { $0.demo == true }.map(\.text)
        terms.removeAll { $0.demo == true }
        let keys = Set(gone.map(Self.key))
        changes.removeAll { keys.contains(Self.key($0.term)) }
        return gone
    }

    // MARK: Parts

    private static func merge(heard: [String], into t: inout DictionaryTerm) {
        for form in heard where !t.soundsLike.contains(form) && t.soundsLike.count < maxHeardForms {
            t.soundsLike.append(form)
        }
    }

    /// Counts a sighting once for each session. Returns true when it counted.
    @discardableResult
    private static func sight(_ sources: inout [DictionaryTerm.Sighting], _ source: DictionarySource, session: String?) -> Bool {
        let i: Int
        if let found = sources.firstIndex(where: { $0.source == source }) {
            i = found
        } else {
            sources.append(.init(source: source, count: 0))
            i = sources.count - 1
        }
        if let session {
            if sources[i].sessions.contains(session) { return false }
            sources[i].sessions.append(session)
            if sources[i].sessions.count > 20 { sources[i].sessions.removeFirst(sources[i].sessions.count - 20) }
        }
        sources[i].count += 1
        return true
    }

    private static func attach(_ evidence: DictionaryTerm.Evidence?, to t: inout DictionaryTerm) {
        guard let evidence, !t.evidence.contains(evidence) else { return }
        t.evidence.append(evidence)
        if t.evidence.count > maxEvidence { t.evidence.removeFirst(t.evidence.count - maxEvidence) }
    }

    private mutating func record(_ action: Change.Action, term: DictionaryTerm, before: DictionaryTerm?, by actor: DictionaryActor,
                                 session: String?, note: String? = nil, now: UTCStamp) {
        let n = (changes.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1
        changes.append(Change(id: "C\(n)", at: now, by: actor.name, action: action, term: term.text, before: before,
                              session: session, note: note, undone: nil))
        if changes.count > Self.maxChanges { changes.removeFirst(changes.count - Self.maxChanges) }
    }
}

/// Finds a word or a phrase in a text: no case, no accents, any space between
/// the words, and never inside a longer word.
public enum WordMatch {
    /// The places of `phrase` in `text`.
    public static func ranges(of phrase: String, in text: String) -> [Range<String.Index>] {
        guard let regex = regex(of: phrase) else { return [] }
        return ranges(of: regex, in: text)
    }

    /// The pattern of a phrase: whole words, any case, any white space between the words.
    static func regex(of phrase: String) -> NSRegularExpression? {
        let words = phrase.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !words.isEmpty else { return nil }
        let pattern = "(?<![\\p{L}\\p{N}])" + words.joined(separator: "\\s+") + "(?![\\p{L}\\p{N}])"
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    static func ranges(of regex: NSRegularExpression, in text: String) -> [Range<String.Index>] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
    }

    /// True when the text has the phrase. `folded` says that the text went through `SearchQuery.fold`.
    public static func contains(_ phrase: String, in text: String, folded: Bool = false) -> Bool {
        let hay = folded ? text : SearchQuery.fold(text)
        let needle = SearchQuery.fold(phrase).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !needle.isEmpty else { return false }
        // Most phrases are not in most texts: a plain search of the first word is a cheap first test.
        guard let first = needle.split(separator: " ").first, hay.contains(first) else { return false }
        return !ranges(of: needle, in: hay).isEmpty
    }
}
