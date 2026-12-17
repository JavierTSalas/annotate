import AnnotateCore
import Foundation
import Observation

/// The Dictionary page: the words that transcripts get right, the new ones to review,
/// and what agents changed, each with Undo.
///
/// Reads and writes go to `dictionary.json` off the main thread, under the store's lock,
/// so the app, the CLI and agents can write at the same time. The page reads the file
/// again when its stamp changes. Without a store (tests of the window) it shows nothing
/// and reads nothing.
@MainActor
@Observable
final class DictionaryModel {
    enum Tab: String, CaseIterable, Hashable {
        case active, new, ignored, agents

        var title: String {
            switch self {
            case .active: return "Active"
            case .new: return "New"
            case .ignored: return "Ignored"
            case .agents: return "Added by agents"
            }
        }
    }

    /// One step that Undo puts back: the terms as they were before, nil for a term that was not there.
    struct Undo: Equatable {
        var text: String
        var before: [String: DictionaryTerm?]
        var id = UUID()
    }

    private(set) var dictionary = SmartDictionary()
    private(set) var loaded = false
    var tab: Tab = .active
    var query = ""
    /// Term ids. More than one with ⌘-click.
    var selection: Set<String> = []
    /// The last step of the person, for 10 s.
    private(set) var undo: Undo?
    /// A refused change, in words.
    private(set) var problem: String?

    @ObservationIgnored let store: DictionaryStore?
    @ObservationIgnored private var stamp: String?
    @ObservationIgnored private var undoTimer: Task<Void, Never>?
    @ObservationIgnored private var writes: Task<Void, Never>?
    @ObservationIgnored var now: () -> UTCStamp = { .now() }

    static let undoSeconds: Double = 10

    init(store: DictionaryStore?) { self.store = store }

    // MARK: What the page shows

    var newCount: Int { dictionary.terms.lazy.filter { $0.state == .suggested }.count }
    var activeCount: Int { dictionary.terms.lazy.filter { $0.state == .active }.count }
    var ignoredCount: Int { dictionary.terms.lazy.filter { $0.state == .ignored }.count }
    var agentChanges: [SmartDictionary.Change] { dictionary.agentChanges }

    func count(_ tab: Tab) -> Int {
        switch tab {
        case .active: return activeCount
        case .new: return newCount
        case .ignored: return ignoredCount
        case .agents: return agentChanges.count
        }
    }

    /// The terms of the tab that match the search: the text, a heard form or the kind.
    var rows: [DictionaryTerm] {
        let state: DictionaryTerm.State
        switch tab {
        case .active: state = .active
        case .new: state = .suggested
        case .ignored: state = .ignored
        case .agents: return []
        }
        let q = SearchQuery.fold(query.trimmingCharacters(in: .whitespaces))
        return dictionary.filter(state: state).filter { t in
            q.isEmpty || SearchQuery.fold(t.text).contains(q) || t.soundsLike.contains { $0.contains(q) } || t.kind.rawValue == q
        }
    }

    /// The agent changes that match the search.
    var changeRows: [SmartDictionary.Change] {
        let q = SearchQuery.fold(query.trimmingCharacters(in: .whitespaces))
        return agentChanges.filter { q.isEmpty || SearchQuery.fold($0.term).contains(q) || SearchQuery.fold($0.by).contains(q) }
    }

    // MARK: Reading

    /// Reads the file when it changed since the last read.
    func refresh() async {
        guard let store else { return }
        let fresh = store.stamp
        guard !loaded || fresh != stamp else { return }
        let read = await Task.detached(priority: .userInitiated) { store.load() }.value
        stamp = fresh
        dictionary = read
        loaded = true
        selection = selection.filter { id in read.terms.contains { $0.id == id } }
    }

    /// While the page shows: agents and the CLI write the file too.
    func watch() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(2))
        }
    }

    // MARK: Changes of the person

    func add(_ text: String, kind: DictionaryTerm.Kind, heardAs: String) {
        let heard = heardAs.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let when = self.now()
        change("Added \(text.trimmingCharacters(in: .whitespaces))", keys: [SmartDictionary.key(text)]) { d in
            _ = try d.add(text, kind: kind, soundsLike: heard, by: .person, now: when)
        }
        tab = .active
    }

    func accept(_ ids: Set<String>) { set(ids, .active, verb: "Accepted") }
    func ignore(_ ids: Set<String>) { set(ids, .ignored, verb: "Ignored") }
    func restore(_ ids: Set<String>) { set(ids, .active, verb: "Restored") }

    func pin(_ id: String, _ on: Bool) {
        guard let t = term(id) else { return }
        var u = SmartDictionary.TermUpdate()
        u.pinned = on
        let when = self.now(), update = u
        change(on ? "Pinned \(t.text)" : "Unpinned \(t.text)", keys: [id]) { d in _ = try d.update(t.text, update, by: .person, now: when) }
    }

    func rename(_ id: String, to text: String) {
        guard let t = term(id), !text.trimmingCharacters(in: .whitespaces).isEmpty, text != t.text else { return }
        var u = SmartDictionary.TermUpdate()
        u.rename = text
        let when = self.now(), update = u
        change("Renamed \(t.text)", keys: [id, SmartDictionary.key(text)]) { d in _ = try d.update(t.text, update, by: .person, now: when) }
    }

    func setKind(_ id: String, _ kind: DictionaryTerm.Kind) {
        guard let t = term(id), t.kind != kind else { return }
        var u = SmartDictionary.TermUpdate()
        u.kind = kind
        let when = self.now(), update = u
        change("\(t.text) is now \(kind.rawValue)", keys: [id]) { d in _ = try d.update(t.text, update, by: .person, now: when) }
    }

    /// Takes a heard form away, for example one that an agent added by mistake.
    func removeHeard(_ id: String, _ form: String) {
        guard let t = term(id) else { return }
        var u = SmartDictionary.TermUpdate()
        u.removeSoundsLike = [form]
        let when = self.now(), update = u
        change("\(t.text) no longer stands for \"\(form)\"", keys: [id]) { d in _ = try d.update(t.text, update, by: .person, now: when) }
    }

    func remove(_ ids: Set<String>) {
        let texts = ids.compactMap { term($0)?.text }
        guard !texts.isEmpty else { return }
        change(texts.count == 1 ? "Removed \(texts[0])" : "Removed \(texts.count) words", keys: ids) { d in
            for text in texts { try d.remove(text, by: .person) }
        }
    }

    /// Puts back a change of an agent.
    func undoAgent(_ change: SmartDictionary.Change) {
        write(done: nil) { d in _ = try d.undo(change: change.id) }
    }

    /// Puts back the last step of the person.
    func undoLast() {
        guard let undo else { return }
        self.undo = nil
        undoTimer?.cancel()
        write(done: nil) { d in
            for (key, before) in undo.before {
                let i = d.terms.firstIndex { $0.id == key }
                if let i, let before { d.terms[i] = before }
                else if let i { d.terms.remove(at: i) }
                else if let before { d.terms.append(before) }
            }
        }
    }

    func clearProblem() { problem = nil }

    // MARK: Parts

    func term(_ id: String) -> DictionaryTerm? { dictionary.terms.first { $0.id == id } }

    private func set(_ ids: Set<String>, _ state: DictionaryTerm.State, verb: String) {
        let texts = ids.compactMap { term($0)?.text }
        guard !texts.isEmpty else { return }
        var u = SmartDictionary.TermUpdate()
        u.state = state
        let when = self.now(), update = u
        change(texts.count == 1 ? "\(verb) \(texts[0])" : "\(verb) \(texts.count) words", keys: ids) { d in
            for text in texts { _ = try d.update(text, update, by: .person, now: when) }
        }
        selection.subtract(ids)
    }

    /// A step of the person: it shows at once, is written off the main thread, and can be undone for 10 s.
    private func change(_ text: String, keys: Set<String>, _ step: @escaping @Sendable (inout SmartDictionary) throws -> Void) {
        let before = Dictionary(uniqueKeysWithValues: keys.map { key in (key, dictionary.terms.first { $0.id == key }) })
        write(done: Undo(text: text, before: before), step)
    }

    private func write(done: Undo?, _ step: @escaping @Sendable (inout SmartDictionary) throws -> Void) {
        problem = nil
        // At once on the screen. A refused step shows its reason and the file stays as it was.
        var shown = dictionary
        do { try step(&shown) } catch {
            problem = (error as? DictionaryFailure)?.description ?? "\(error)"
            return
        }
        dictionary = shown
        if let done { showUndo(done) }
        guard let store else { return }
        let previous = writes
        writes = Task { [weak self] in
            await previous?.value
            let result = await Task.detached(priority: .userInitiated) { () -> Result<SmartDictionary, Error> in
                do {
                    try store.update { d in try step(&d) }
                    return .success(store.load())
                } catch { return .failure(error) }
            }.value
            guard let self else { return }
            switch result {
            case .success(let d):
                self.dictionary = d
                self.stamp = store.stamp
            case .failure(let error):
                self.problem = (error as? DictionaryFailure)?.description ?? "\(error)"
                self.stamp = nil
                self.loaded = false
                await self.refresh()
            }
        }
    }

    private func showUndo(_ u: Undo) {
        undo = u
        undoTimer?.cancel()
        undoTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.undoSeconds))
            guard !Task.isCancelled, let self, self.undo?.id == u.id else { return }
            self.undo = nil
        }
    }

    /// Waits for the writes in flight. For tests.
    func settle() async { await writes?.value }
}
