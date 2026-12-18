import AnnotateCore
import Foundation

/// What the session list shows: a scope from the sidebar and a sort order,
/// applied on top of the search hits. Pure, so the tests can drive it.
struct LibraryOrganizer: Equatable {
    enum Scope: Hashable {
        case all, pinned, today, week, moments, openItems, notSynced
        case person(String)
        case topic(String)

        var title: String {
            switch self {
            case .all: return "All sessions"
            case .pinned: return "Pinned"
            case .today: return "Today"
            case .week: return "Last 7 days"
            case .moments: return "With moments"
            case .openItems: return "Open items"
            case .notSynced: return "Only on this Mac"
            case .person(let name): return name
            case .topic(let name): return name
            }
        }

        var symbol: String {
            switch self {
            case .all: return "tray.full"
            case .pinned: return "pin"
            case .today: return "sun.max"
            case .week: return "calendar"
            case .moments: return "scribble.variable"
            case .openItems: return "checklist"
            case .notSynced: return "internaldrive"
            case .person: return "person"
            case .topic: return "number"
            }
        }

        /// The scopes that the library counts.
        static let smart: [Scope] = [.all, .pinned, .today, .week, .moments, .openItems, .notSynced]
        /// The rows at the top of the sidebar. "Today" is in "Last 7 days", and "With moments"
        /// is a filter under the search, so neither is a row of its own.
        static let sidebar: [Scope] = [.all, .pinned, .week, .openItems, .notSynced]
    }

    enum Sort: String, CaseIterable, Hashable {
        case newest = "Newest first"
        case oldest = "Oldest first"
        case longest = "Longest first"
        case moments = "Most moments"
        case title = "Title"
    }

    var scope: Scope = .all
    var sort: Sort = .newest

    /// The hits in scope, in order.
    func apply(_ hits: [LibraryHit], pinned: Set<String>, byRelevance: Bool = false, now: Date = Date(),
               calendar: Calendar = .current) -> [LibraryHit] {
        let kept = hits.filter { Self.matches(scope, $0.entry, pinned: pinned, now: now, calendar: calendar) }
        // The best match first, until the person picks another order.
        if byRelevance && sort == .newest {
            return kept.sorted { $0.score != $1.score ? $0.score > $1.score : $0.entry.startedAt > $1.entry.startedAt }
        }
        switch sort {
        case .newest: return kept.sorted { $0.entry.startedAt > $1.entry.startedAt }
        case .oldest: return kept.sorted { $0.entry.startedAt < $1.entry.startedAt }
        case .longest: return kept.sorted { ($0.entry.durationMs ?? 0) > ($1.entry.durationMs ?? 0) }
        case .moments: return kept.sorted { $0.entry.moments > $1.entry.moments }
        case .title:
            // One title for each row, not one for each comparison: a title takes work to make.
            let titled = kept.map { (hit: $0, title: $0.entry.displayTitle) }
            return titled.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.map(\.hit)
        }
    }

    static func matches(_ scope: Scope, _ e: LibraryEntry, pinned: Set<String>, now: Date = Date(),
                        calendar: Calendar = .current) -> Bool {
        switch scope {
        case .all: return true
        case .pinned: return pinned.contains(e.id)
        case .today: return calendar.isDate(e.startedAt.date, inSameDayAs: now)
        case .week: return now.timeIntervalSince(e.startedAt.date) < 7 * 86_400
        case .moments: return e.moments > 0
        case .openItems: return e.openItems > 0
        case .notSynced: return e.sync.state != .synced
        case .person(let name): return e.people.contains { $0.shortLabel == name }
        case .topic(let name): return (e.insights?.topics ?? []).contains(name) || (e.insights?.tags ?? []).contains(name)
        }
    }

    /// People by the number of sessions with them, then by name. The made-up people of the
    /// agent demo are not the person's people, so the demo counts for none.
    static func people(_ entries: [LibraryEntry], limit: Int = 8) -> [(name: String, count: Int)] {
        ranked(entries.filter { $0.isDemo != true }.flatMap { Set($0.people.map(\.shortLabel)) }, limit: limit)
    }

    /// Topics and tags by the number of sessions, then by name. Not those of the agent demo.
    static func topics(_ entries: [LibraryEntry], limit: Int = 8) -> [(name: String, count: Int)] {
        ranked(entries.filter { $0.isDemo != true }.flatMap { Set(($0.insights?.topics ?? []) + ($0.insights?.tags ?? [])) }, limit: limit)
    }

    private static func ranked(_ names: [String], limit: Int) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for n in names where !n.isEmpty { counts[n, default: 0] += 1 }
        let sorted = counts.sorted { (a: (key: String, value: Int), b: (key: String, value: Int)) -> Bool in
            a.value == b.value ? a.key < b.key : a.value > b.value
        }
        return sorted.prefix(limit).map { (name: $0.key, count: $0.value) }
    }
}

/// Pinned sessions, kept in the app's defaults by session id. With the key of the
/// topics, the topics that the person pinned to the sidebar.
struct PinStore {
    let defaults: UserDefaults
    var key = PinStore.key
    static let key = "SessionsPinned"
    static let topicsKey = "SessionsPinnedTopics"

    func load() -> Set<String> { Set(defaults.stringArray(forKey: key) ?? []) }
    func save(_ ids: Set<String>) { defaults.set(ids.sorted(), forKey: key) }
}
