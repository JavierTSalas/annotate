import AnnotateCore
import AppKit
import Observation
import SwiftUI

/// One search over everything: sessions, people, words, drawings, text that was on
/// screen, meetings, settings and actions. ⌘K opens it from any page.
@MainActor
@Observable
final class GlobalSearch {
    enum Action: String, CaseIterable {
        case record, meetings, calendar, dictionary, storage, agentDemo, connectAgent, guide, light, dark, automatic

        @MainActor var title: String {
            switch self {
            case .record: return RecordingStatus.shared.since == nil ? "Start recording" : "Stop recording"
            case .meetings: return "Show meetings only"
            case .calendar: return "Open the calendar"
            case .dictionary: return "Open the dictionary"
            case .storage: return "Free up space on this Mac"
            case .agentDemo: return "Try the agent demo"
            case .connectAgent: return "Connect an AI agent"
            case .guide: return "Show the guide"
            case .light: return "Light appearance"
            case .dark: return "Dark appearance"
            case .automatic: return "Automatic appearance"
            }
        }

        var symbol: String {
            switch self {
            case .record: return "record.circle"
            case .meetings: return "video"
            case .calendar: return "calendar"
            case .dictionary: return "character.book.closed"
            case .storage: return "externaldrive"
            case .agentDemo: return "play.rectangle"
            case .connectAgent: return "sparkles"
            case .guide: return "questionmark.circle"
            case .light: return "sun.max"
            case .dark: return "moon"
            case .automatic: return "circle.lefthalf.filled"
            }
        }

        var words: String {
            switch self {
            case .record: return "record capture start stop new"
            case .meetings: return "meetings calls invites"
            case .calendar: return "calendar week schedule"
            case .dictionary: return "dictionary words terms names spelling vocabulary"
            case .storage: return "storage drive space offload"
            case .agentDemo: return "demo example agent snack budget learn add"
            case .connectAgent: return "agent claude mcp connect ai"
            case .guide: return "guide help tour learn how"
            case .light, .dark, .automatic: return "appearance theme light dark automatic mode"
            }
        }
    }

    enum Target: Equatable {
        case session(String, Int64?)
        case invite(String)
        case person(String)
        case settings(SettingsWindow.Pane)
        case action(Action)
        case showAll(String)
    }

    struct Row: Identifiable, Equatable {
        var id: String
        var title: String
        var detail: String?
        var time: String?
        var symbol: String
        var entry: LibraryEntry?
        var person: LibraryPerson?
        var picture = false
        var target: Target
    }

    struct Group: Identifiable, Equatable {
        var id: String { title }
        var title: String
        var rows: [Row]
        var total: Int
    }

    private(set) var isOpen = false
    private(set) var groups: [Group] = []
    /// The words that were searched instead, after a typing error.
    private(set) var corrected: String?
    var selected: String?
    var text = "" {
        didSet { if text != oldValue { pending = Task { await update() } } }
    }
    @ObservationIgnored private(set) var pending: Task<Void, Never>?
    @ObservationIgnored var run: ((Target) -> Void)?
    @ObservationIgnored private let library: LibraryModel
    @ObservationIgnored private var generation = 0
    static let limit = 5

    init(library: LibraryModel) { self.library = library }

    var rows: [Row] { groups.flatMap(\.rows) }
    var query: SearchQuery { SearchQuery(corrected ?? text) }
    /// What VoiceOver says after each change.
    var announcement: String {
        if text.isEmpty { return "Search everything" }
        let n = groups.reduce(0) { $0 + $1.total }
        return n == 0 ? "No results" : "\(n) result\(n == 1 ? "" : "s")"
    }

    func open() {
        guard !isOpen else { return }
        isOpen = true
        text = ""
        corrected = nil
        groups = suggestions()
        selected = rows.first?.id
    }

    func close() {
        isOpen = false
        generation += 1
    }

    func move(_ delta: Int) {
        let all = rows
        guard !all.isEmpty else { return }
        let i = all.firstIndex { $0.id == selected }.map { $0 + delta } ?? 0
        selected = all[(i + all.count) % all.count].id
    }

    /// ⌘1 to ⌘5: the first row of a group.
    func jump(to group: Int) {
        if groups.indices.contains(group) { selected = groups[group].rows.first?.id }
    }

    func choose(_ row: Row? = nil) {
        if let row = row ?? rows.first(where: { $0.id == selected }) { run?(row.target) }
    }

    /// Before the first letter: what people mostly want next.
    private func suggestions() -> [Group] {
        let recent = library.visible.prefix(4).map { Self.row($0, prefix: "recent") }
        var out: [Group] = []
        if !recent.isEmpty { out.append(Group(title: "Recent", rows: recent, total: recent.count)) }
        let actions = [Action.record, .meetings, .connectAgent, .guide].map(Self.row)
        out.append(Group(title: "Actions", rows: actions, total: actions.count))
        return out
    }

    private func update() async {
        generation += 1
        let mine = generation, text = self.text
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            corrected = nil
            groups = suggestions()
            selected = rows.first?.id
            return
        }
        let store = library.library, invites = library.upcoming + library.missed, people = library.people
        let limit = Self.limit
        let found = await Task.detached(priority: .userInitiated) { () -> ([Group], String?) in
            let result = store.find(text, best: limit)
            let words = result.corrected ?? text
            let query = SearchQuery(words)
            var groups: [Group] = []

            // People first: "who was that with" is the most common question.
            let names = query.terms.isEmpty ? [] : people.filter { query.matches(allIn: $0.name) }
            if !names.isEmpty {
                groups.append(Group(title: "People", rows: names.prefix(3).map {
                    Row(id: "person:" + $0.name, title: $0.name, detail: "\($0.count) session\($0.count == 1 ? "" : "s")",
                        symbol: "person", person: LibraryPerson(name: $0.name), target: .person($0.name))
                }, total: names.count))
            }
            if !result.hits.isEmpty {
                var rows = result.hits.map { Self.row($0, prefix: "session") }
                if result.total > limit {
                    rows.append(Row(id: "all", title: "Show all \(result.total) sessions", symbol: "arrow.right", target: .showAll(words)))
                }
                groups.append(Group(title: "Sessions", rows: rows, total: result.total))
            }
            let meetings = query.terms.isEmpty ? [] : invites.filter { item in
                query.matches(allIn: ([item.title] + item.people.map { $0.shortLabel + " " + ($0.email ?? "") }).joined(separator: " "))
            }
            if !meetings.isEmpty {
                groups.append(Group(title: "Calendar", rows: meetings.prefix(limit).map {
                    Row(id: $0.id, title: $0.title, detail: $0.people.isEmpty ? nil : "With " + $0.people.prefix(3).map(\.shortLabel).joined(separator: ", "),
                        time: $0.start.date.formatted(.dateTime.month(.abbreviated).day().hour().minute()), symbol: "calendar", target: .invite($0.id))
                }, total: meetings.count))
            }
            func lines(_ title: String, _ symbol: String, _ kinds: [SearchDocument.Kind], picture: Bool = false) {
                let found = store.findLines(words, kinds: kinds, limit: limit)
                guard !found.hits.isEmpty else { return }
                groups.append(Group(title: title, rows: found.hits.enumerated().map { i, hit in
                    Row(id: "\(title):\(hit.entry.id):\(hit.offsetMs ?? -1):\(i)", title: hit.snippet ?? "", detail: hit.entry.displayTitle,
                        time: hit.offsetMs.map(SessionsStyle.clock), symbol: symbol, entry: hit.entry, picture: picture,
                        target: .session(hit.entry.id, hit.offsetMs))
                }, total: found.total))
            }
            lines("Said", "quote.opening", [.transcript])
            lines("Moments and to-dos", "scribble.variable", [.moment, .action], picture: true)
            lines("On screen", "macwindow", [.screen, .onScreen])
            return (groups, result.corrected)
        }.value
        guard mine == generation, isOpen else { return }
        var all = found.0
        let query = SearchQuery(text)
        let panes = SettingsIndex.entries.filter { query.matches(allIn: $0.title + " " + $0.pane.title + " " + $0.words) }
        if !panes.isEmpty {
            all.append(Group(title: "Settings", rows: panes.prefix(Self.limit).map {
                Row(id: "setting:" + $0.title, title: $0.title, detail: "Settings › " + $0.pane.title, symbol: $0.pane.symbol, target: .settings($0.pane))
            }, total: panes.count))
        }
        let actions = Action.allCases.filter { query.matches(allIn: $0.title + " " + $0.words) }
        if !actions.isEmpty { all.append(Group(title: "Actions", rows: actions.map(Self.row), total: actions.count)) }
        corrected = found.1
        if all != groups { groups = all }
        if selected == nil || !rows.contains(where: { $0.id == selected }) { selected = rows.first?.id }
    }

    private static func row(_ a: Action) -> Row {
        Row(id: "action:" + a.rawValue, title: a.title, symbol: a.symbol, target: .action(a))
    }

    private nonisolated static func row(_ hit: LibraryHit, prefix: String) -> Row {
        let e = hit.entry
        var detail = hit.place == .title ? e.subtitle : hit.snippet
        if detail == nil, !e.people.isEmpty { detail = "With " + e.people.prefix(3).map(\.shortLabel).joined(separator: ", ") }
        return Row(id: "\(prefix):\(e.id)", title: e.displayTitle, detail: detail,
                   time: e.startedAt.date.formatted(.dateTime.month(.abbreviated).day().hour().minute()),
                   symbol: "play.rectangle", entry: e, picture: true, target: .session(e.id, hit.offsetMs))
    }
}

/// The settings that the search panel finds, with the words that people use for them.
enum SettingsIndex {
    struct Entry { let title: String, pane: SettingsWindow.Pane, words: String }

    static let entries: [Entry] = [
        .init(title: "Hotkey", pane: .general, words: "shortcut keyboard pen draw"),
        .init(title: "Hold for the wheel", pane: .general, words: "radial menu hold"),
        .init(title: "Ink fades after", pane: .general, words: "expire disappear time timer"),
        .init(title: "Ink color", pane: .general, words: "colour pen"),
        .init(title: "Ink width", pane: .general, words: "thickness line pen"),
        .init(title: "Appearance", pane: .general, words: "theme light dark automatic"),
        .init(title: "Onboarding", pane: .general, words: "setup welcome tutorial"),
        .init(title: "System audio", pane: .recording, words: "sound meeting others"),
        .init(title: "Microphone", pane: .recording, words: "mic voice me"),
        .init(title: "Video quality", pane: .recording, words: "resolution 4k 1080p frame rate fps"),
        .init(title: "Moments", pane: .recording, words: "pause gap drawing screenshot"),
        .init(title: "Save where each moment was", pane: .recording, words: "window title url privacy"),
        .init(title: "Transcript", pane: .recording, words: "transcribe language speech words"),
        .init(title: "Sounds", pane: .notices, words: "cue volume audio start stop mute"),
        .init(title: "Banners", pane: .notices, words: "notifications alerts notify"),
        .init(title: "When a call starts", pane: .meetings, words: "record automatically offer meet"),
        .init(title: "Calendar title and invitees", pane: .meetings, words: "names people google"),
        .init(title: "Share the session folder", pane: .meetings, words: "invitees access domain"),
        .init(title: "Smart search", pane: .ai, words: "automatic names ai titles summary keywords apple intelligence private"),
        .init(title: "AI provider", pane: .ai, words: "claude code codex openrouter openai compatible ollama lm studio model key endpoint"),
        .init(title: "Hide short clips", pane: .sync, words: "tests length"),
        .init(title: "Sessions folder", pane: .sync, words: "location path files"),
        .init(title: "Google Drive", pane: .sync, words: "sync backup upload account sign in"),
        .init(title: "Keep sessions on this Mac", pane: .sync, words: "storage offload days space"),
        .init(title: "Connected agents", pane: .agents, words: "mcp claude codex cursor vs code connect"),
        .init(title: "Screen Recording", pane: .permissions, words: "allow access privacy"),
        .init(title: "Microphone permission", pane: .permissions, words: "allow access"),
        .init(title: "Browser access", pane: .permissions, words: "automation web page url allow"),
    ]
}

// MARK: The panel

struct SearchPanel: View {
    /// False for the panel that is built ahead of time, off screen: VoiceOver must not read it.
    var announces = true
    @Bindable var model: GlobalSearch
    var focused: FocusState<Bool>.Binding
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.38)
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                field
                Rectangle().fill(Palette.hairline).frame(height: 1)
                results
                Rectangle().fill(Palette.hairline).frame(height: 1)
                footer
            }
            .frame(maxWidth: 660)
            .floating(radius: 14, line: Palette.stroke, shadow: 0.3, blur: 30)
            .padding(.horizontal, 24)
            .padding(.top, 84)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Search everything")
            .accessibilityAddTraits(.isModal)
        }
        .onChange(of: model.groups) { _, _ in
            guard announces else { return }
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: model.announcement, .priority: NSAccessibilityPriorityLevel.low.rawValue])
        }
    }

    private static let prompt = "Search words, people, screens, settings"

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(Palette.textSecondary)
            // The field cuts its own prompt at the baseline the first time it shows with the focus.
            TextField(Self.prompt, text: $model.text, prompt: Text(verbatim: ""))
                .textFieldStyle(.plain).font(.system(size: 17)).foregroundStyle(Palette.text)
                .focused(focused)
                .background(alignment: .leading) {
                    if model.text.isEmpty {
                        Text(Self.prompt).font(.system(size: 17)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                            .accessibilityHidden(true)
                    }
                }
            if !model.text.isEmpty {
                Button { model.text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 14)) }
                    .buttonStyle(.plain).foregroundStyle(Palette.textTertiary)
                    .help("Clear").accessibilityLabel("Clear the search")
            }
        }
        .padding(.horizontal, 18).frame(height: 54)
    }

    @ViewBuilder private var results: some View {
        if model.groups.isEmpty {
            EmptyMessage(symbol: "magnifyingglass", title: "Nothing matches “\(model.text)”",
                         detail: "Try one word that someone said, a name, or a word that was on the screen.")
                .frame(maxWidth: .infinity).frame(height: 240)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if let c = model.corrected {
                            Text("Showing results for “\(c)”").font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                                .padding(.horizontal, 12).padding(.top, 8)
                        }
                        ForEach(model.groups) { group in
                            HStack {
                                SectionTitle(group.title)
                                Spacer()
                                if group.total > group.rows.count {
                                    Text("\(group.rows.count) of \(group.total)").font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
                                }
                            }
                            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 3)
                            ForEach(group.rows) { row in
                                SearchRow(row: row, words: model.query.highlights, selected: row.id == model.selected)
                                    .id(row.id)
                                    .onTapGesture { model.choose(row) }
                                    .onHover { if $0 { model.selected = row.id } }
                                    .accessibilityAction { model.choose(row) }
                            }
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 10)
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: 440)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: model.selected) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            hint("↑↓", "Move")
            hint("↩", "Open")
            hint("esc", "Close")
            Spacer()
            Text("Tip: with:dana   is:meeting   after:monday").font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
        }
        .padding(.horizontal, 16).frame(height: 36)
        .accessibilityHidden(true)
    }

    private func hint(_ keys: String, _ text: String) -> some View {
        HStack(spacing: 5) { KeyHint(keys); Text(text).font(.system(size: 11)).foregroundStyle(Palette.textTertiary) }
    }
}

struct SearchRow: View {
    let row: GlobalSearch.Row
    let words: [String]
    let selected: Bool

    var body: some View {
        HStack(spacing: 11) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(Highlighter.mark(row.title, words: words)).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
                if let detail = row.detail {
                    Text(Highlighter.mark(detail, words: words)).font(.system(size: 12)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let time = row.time { Text(time).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Palette.textTertiary) }
        }
        .padding(.horizontal, 10).frame(height: row.detail == nil ? 38 : 48)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? Palette.selection : .clear))
        .contentShape(Rectangle())
        .help(row.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([row.title, row.detail, row.time].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var icon: some View {
        if let person = row.person {
            PersonAvatar(person: person, size: 28).frame(width: 46)
        } else if row.picture, let entry = row.entry {
            Poster(entry: entry, radius: 5).frame(width: 46, height: 29)
        } else {
            Image(systemName: row.symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(selected ? Palette.coralText : Palette.textSecondary)
                .frame(width: 46)
        }
    }
}

/// Marks the words of a search in a text.
enum Highlighter {
    static func mark(_ text: String, words: [String]) -> AttributedString {
        var out = AttributedString(text)
        guard !words.isEmpty else { return out }
        for w in words where w.count > 1 {
            var from = text.startIndex
            while let r = text.range(of: w, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
                // Only at the start of a word, as the search matches.
                let starts = r.lowerBound == text.startIndex || !text[text.index(before: r.lowerBound)].isLetter
                if starts, let lo = AttributedString.Index(r.lowerBound, within: out), let hi = AttributedString.Index(r.upperBound, within: out) {
                    out[lo..<hi].backgroundColor = Palette.highlight
                }
                from = r.upperBound
            }
        }
        return out
    }
}
