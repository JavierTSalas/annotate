import AnnotateCore
import Foundation

/// Looks at `dictionary.json` every few seconds (one file stat) and announces words that are new.
///
/// A word is announced once: in the "Transcript ready" banner when a transcript learned it,
/// else in one "New words" banner. While a session is in its transcript, the watch waits,
/// so that the words go into that banner.
@MainActor
final class DictionaryWatch {
    private let store: DictionaryStore
    private let interval: Duration
    private var baseline: SmartDictionary?
    private var lastStamp: String?
    /// The state of the file that `baseline` holds.
    private var settledStamp: String?
    /// Keys of words that a banner named.
    private var announced: Set<String> = []
    private var task: Task<Void, Never>?
    /// True while a session waits for its transcript.
    var busy: @MainActor () -> Bool = { !(PostSession.shared?.pending.isEmpty ?? true) }
    var announce: @MainActor ([String]) -> Void = { NoticeCenter.shared.announce(Notices.newWords($0)) }

    init(store: DictionaryStore = DictionaryStore(), interval: Duration = .seconds(4)) {
        self.store = store
        self.interval = interval
    }

    func start() {
        guard task == nil else { return }
        baseline = store.load()
        lastStamp = store.stamp
        settledStamp = lastStamp
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: self?.interval ?? .seconds(4))
                self?.check()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// One look. Announces when the file changed and then stayed the same for one interval.
    func check() {
        let stamp = store.stamp
        if stamp != lastStamp {
            lastStamp = stamp
            return
        }
        guard stamp != settledStamp, !busy(), let before = baseline else { return }
        settledStamp = stamp
        let now = store.load()
        guard now != before else { return }
        baseline = now
        let fresh = claim(DictionaryNews.newWords(before: before, after: now))
        if !fresh.isEmpty { announce(fresh) }
    }

    /// The words of the list that no banner named yet. They count as named from now on.
    func claim(_ words: [String]) -> [String] {
        let fresh = words.filter { !announced.contains(SmartDictionary.key($0)) }
        for w in fresh { announced.insert(SmartDictionary.key(w)) }
        return fresh
    }
}
