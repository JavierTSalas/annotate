import AnnotateCore
import AppKit
import SwiftUI

/// The words that transcripts get right: names, products, acronyms and code words.
///
/// Tabs: Active, New (suggestions to accept or ignore), Ignored, and Added by agents with
/// Undo for each change. Keyboard: ↑ ↓ move, Return accepts (or restores), Delete ignores,
/// ⌘-click picks more than one. Every step of the person can be undone for 10 s.
struct DictionaryView: View {
    @Bindable var model: DictionaryModel
    let onOpenSession: (String) -> Void
    @State private var adding = false
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool

    var body: some View {
        NarrowPage { narrow in page(narrow) }
            .background(Palette.ground, ignoresSafeAreaEdges: [])
            .whileShown { await model.watch() }
    }

    private func page(_ narrow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HeaderRow(line: false) {
                WindowButtonsSpace()
                Spacer()
            }
            VStack(alignment: .leading, spacing: 14) {
                PageTitle("Dictionary", detail: detail)
                let line = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                line {
                    SegmentedSwitch(options: DictionaryModel.Tab.allCases.map { (value: $0, title: $0.title, symbol: nil as String?, count: Optional(model.count($0))) },
                                    selection: $model.tab)
                    if !narrow { Spacer(minLength: 8) }
                    HStack(spacing: 10) {
                        SearchField(text: $model.query, prompt: "Search words", focused: $searchFocused).frame(width: narrow ? nil : 200)
                        Button { adding = true } label: { Label("Add word", systemImage: "plus") }
                            .buttonStyle(CoralButton())
                            .keyboardShortcut("n", modifiers: .command)
                            .help("Add a word that transcripts should get right (⌘N)")
                    }
                }
                if adding {
                    AddWordCard(narrow: narrow, onAdd: { text, kind, heard in
                        model.add(text, kind: kind, heardAs: heard)
                        adding = false
                    }, onCancel: { adding = false })
                    .transition(.opacity)
                }
                if let problem = model.problem {
                    HStack(spacing: 8) {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.coralText)
                        Button("OK") { model.clearProblem() }.buttonStyle(QuietButton())
                    }
                    .font(.system(size: 12.5))
                }
            }
            .padding(.top, 8).padding(.bottom, 14)
            .pageColumn()
            Rectangle().fill(Palette.hairline).frame(height: 1)
            Group {
                if model.tab == .agents { changes } else { list }
            }
            .fills(alignment: .top)
            .overlay(alignment: .bottom) { undoBar }
        }
    }

    private var detail: String {
        "\(model.activeCount) words that transcripts get right. Annotate learns them from people, screens, agents and your fixes, all on this Mac."
    }

    // MARK: Terms

    private var list: some View {
        let rows = model.rows
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if rows.isEmpty, model.loaded || model.store == nil { empty }
                    ForEach(rows) { t in
                        TermRow(term: t, tab: model.tab, selected: model.selection.contains(t.id), model: model,
                                onOpenSession: onOpenSession)
                            .id(t.id)
                            .onTapGesture {
                                if NSEvent.modifierFlags.contains(.command) { toggle(t.id) } else { pick(t.id) }
                            }
                    }
                }
                .padding(.vertical, 10)
                .pageColumn(innerPadding: 12)
            }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { move(1, rows, proxy) }
            .onKeyPress(.upArrow) { move(-1, rows, proxy) }
            .onKeyPress(.return) {
                guard !model.selection.isEmpty else { return .ignored }
                if model.tab == .ignored { model.restore(model.selection) } else if model.tab == .new { model.accept(model.selection) }
                return .handled
            }
            .onKeyPress(.delete) {
                guard !model.selection.isEmpty, model.tab != .ignored else { return .ignored }
                model.ignore(model.selection)
                return .handled
            }
            .accessibilityLabel("\(model.tab.title) words")
        }
    }

    @ViewBuilder private var empty: some View {
        switch model.tab {
        case .new:
            EmptyMessage(symbol: "character.book.closed", title: "No new words",
                         detail: "A word seen in two sessions, or on screen and in speech, shows here for you to accept or ignore.")
        case .ignored:
            EmptyMessage(symbol: "eye.slash", title: "Nothing ignored", detail: "An ignored word never comes back by itself.")
        default:
            EmptyMessage(symbol: "character.book.closed", title: model.query.isEmpty ? "No words yet" : "No match",
                         detail: model.query.isEmpty ? "People of your meetings, names on screen and words that agents write come in after each session." : nil)
        }
    }

    private func pick(_ id: String) {
        model.selection = [id]
        listFocused = true
    }

    private func toggle(_ id: String) {
        if model.selection.contains(id) { model.selection.remove(id) } else { model.selection.insert(id) }
        listFocused = true
    }

    private func move(_ step: Int, _ rows: [DictionaryTerm], _ proxy: ScrollViewProxy) -> SwiftUI.KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        let at = rows.firstIndex { model.selection.contains($0.id) }
        let next = at.map { min(max($0 + step, 0), rows.count - 1) } ?? (step > 0 ? 0 : rows.count - 1)
        model.selection = [rows[next].id]
        proxy.scrollTo(rows[next].id)
        return .handled
    }

    // MARK: Agent changes

    private var changes: some View {
        let rows = model.changeRows
        return ScrollView {
            LazyVStack(spacing: 2) {
                if rows.isEmpty {
                    EmptyMessage(symbol: "character.book.closed", title: "No changes by agents",
                                 detail: "When an agent adds a word or fixes a transcript, it shows here with its reason, and you can undo it.")
                }
                ForEach(rows) { ChangeRow(change: $0, model: model, onOpenSession: onOpenSession) }
            }
            .padding(.vertical, 10)
            .pageColumn(innerPadding: 12)
        }
    }

    // MARK: Undo

    @ViewBuilder private var undoBar: some View {
        if let undo = model.undo {
            HStack(spacing: 12) {
                Text(undo.text).font(.system(size: 13)).foregroundStyle(Palette.text).lineLimit(1)
                Button("Undo") { model.undoLast() }.buttonStyle(QuietButton())
            }
            .padding(.leading, 16).padding(.trailing, 8).frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface)
                .shadow(color: .black.opacity(0.18), radius: 10, y: 3))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline))
            .padding(.bottom, 18)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(undo.text)
        }
    }
}

/// "Add word": the word, its kind, and what the recognizer wrote for it.
private struct AddWordCard: View {
    var narrow = false
    let onAdd: (String, DictionaryTerm.Kind, String) -> Void
    let onCancel: () -> Void
    @State private var text = ""
    @State private var kind: DictionaryTerm.Kind = .other
    @State private var heard = ""
    @FocusState private var focused: Bool

    var body: some View {
        Card(padding: 14) {
            let line = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            line {
                HStack(spacing: 10) {
                    TextField("Word or name, for example kubectl", text: $text)
                        .textFieldStyle(.roundedBorder).focused($focused).frame(minWidth: 200)
                        .onSubmit(add)
                    ChoiceMenu("Kind", selection: $kind) {
                        ForEach(DictionaryTerm.Kind.allCases, id: \.self) { Text(DictionaryRows.kindTitle($0)).tag($0) }
                    }
                }
                HStack(spacing: 10) {
                    TextField("Heard as (optional), for example cube cuddle", text: $heard)
                        .textFieldStyle(.roundedBorder).frame(minWidth: 200)
                        .onSubmit(add)
                    Button("Add", action: add).buttonStyle(CoralButton())
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Cancel", action: onCancel).buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                }
            }
            .font(.system(size: 13))
        }
        .onAppear { focused = true }
    }

    private func add() {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        onAdd(text, kind, heard)
    }
}

enum DictionaryRows {
    static func kindTitle(_ k: DictionaryTerm.Kind) -> String {
        switch k {
        case .person: return "Person"
        case .product: return "Product"
        case .acronym: return "Acronym"
        case .code: return "Code"
        case .other: return "Other"
        }
    }

    /// Where a word came from, as a person says it. The count stands where it means something:
    /// how many times the word was seen or heard.
    static func origin(_ s: DictionarySource, count: Int) -> String {
        let times = count > 1 ? " \(count) times" : ""
        switch s {
        case .user: return "Added by you"
        case .people: return "From your meetings"
        case .screen: return "Seen in window titles" + times
        case .onScreen: return "Seen in screenshots" + times
        case .spoken: return "Heard in recordings" + times
        case .correction: return "From your correction"
        case .agent: return "Added by an agent"
        case .ai: return "Found by AI"
        }
    }

    /// The line under a word: where it came from, the strongest first, how often it was used, and the day.
    /// The name line says which agent added it, so this line does not say it again.
    static func facts(_ t: DictionaryTerm, day: String? = nil) -> String {
        let named = t.addedBy.map { $0 != DictionaryActor.personName } ?? false
        var parts = t.sources.sorted { $0.count != $1.count ? $0.count > $1.count : $0.source.rawValue < $1.source.rawValue }
            .filter { !(named && $0.source == .agent) }
            .map { origin($0.source, count: $0.count) }
        if t.uses > 0 { parts.append(t.uses == 1 ? "Used once" : "Used \(t.uses) times") }
        if let day { parts.append(day) }
        return parts.joined(separator: " · ")
    }
}

/// One word: the text, its kind, what it was heard as, where it came from, and its actions.
private struct TermRow: View {
    let term: DictionaryTerm
    let tab: DictionaryModel.Tab
    let selected: Bool
    let model: DictionaryModel
    let onOpenSession: (String) -> Void
    @State private var hover = false
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var editFocused: Bool

    // In parts: the compiler took 1.9 seconds for this row as one expression.
    var body: some View {
        content
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ground))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .contextMenu { menu }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityLabel(accessibilityText)
            .accessibilityAction(named: Text(primaryName)) { primary() }
            .accessibilityAction(named: Text(secondaryName)) { secondary() }
    }

    private var ground: Color { selected ? Palette.selection : hover ? Palette.hover : Color.clear }
    private var primaryName: String { tab == .ignored ? "Restore" : tab == .new ? "Accept" : "Edit" }
    private var secondaryName: String { tab == .ignored ? "Remove" : "Ignore" }

    private func secondary() {
        if tab == .ignored { model.remove([term.id]) } else { model.ignore([term.id]) }
    }

    private var content: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                nameLine
                detailLine.font(.system(size: 12)).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let session = lastSession {
                IconButton(symbol: "arrow.up.right.square", help: "Open the session where it was seen") { onOpenSession(session) }
                    .opacity(hover || selected ? 1 : 0)
            }
            actions
        }
    }

    private var lastSession: String? { term.evidence.last?.session ?? term.sources.flatMap(\.sessions).last }

    private var nameLine: some View {
        HStack(spacing: 8) {
            if editing {
                TextField("Word", text: $draft).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                    .focused($editFocused)
                    .onSubmit { model.rename(term.id, to: draft); editing = false }
                    .onExitCommand { editing = false }
            } else {
                Text(term.text).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    .textSelection(.enabled)
            }
            // "Other" says nothing about a word.
            if term.kind != .other { Chip(text: DictionaryRows.kindTitle(term.kind), strong: false) }
            if term.pinned {
                Image(systemName: "pin.fill").font(.system(size: 10.5)).foregroundStyle(Palette.coralText)
                    .accessibilityLabel("Pinned")
            }
            if let by = term.addedBy, by != DictionaryActor.personName {
                Text("Added by \(by)").font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
            }
        }
    }

    private var heardLine: String {
        let forms: [String] = term.soundsLike.prefix(4).map { (form: String) -> String in "“\(form)”" }
        return "Heard as " + forms.joined(separator: ", ")
    }

    private var detailLine: some View {
        let facts: String = DictionaryRows.facts(term, day: SessionsStyle.day(term.lastSeen))
        return HStack(spacing: 5) {
            if !term.soundsLike.isEmpty {
                Text(heardLine).foregroundStyle(Palette.textSecondary)
                Text("·").foregroundStyle(Palette.textTertiary)
            }
            Text(facts).foregroundStyle(Palette.textTertiary)
        }
    }

    @ViewBuilder private var actions: some View {
        switch tab {
        case .new:
            Button("Ignore") { model.ignore([term.id]) }.buttonStyle(QuietButton())
            Button("Accept") { model.accept([term.id]) }.buttonStyle(CoralButton())
        case .ignored:
            Button("Restore") { model.restore([term.id]) }.buttonStyle(QuietButton())
        default:
            IconButton(symbol: term.pinned ? "pin.slash" : "pin", help: term.pinned ? "Unpin" : "Pin: it never fades, and agents cannot change it") {
                model.pin(term.id, !term.pinned)
            }
            .opacity(hover || selected || term.pinned ? 1 : 0)
            IconButton(symbol: "eye.slash", help: "Ignore: transcripts stop using it") { model.ignore([term.id]) }
                .opacity(hover || selected ? 1 : 0)
        }
    }

    @ViewBuilder private var menu: some View {
        Button("Edit") { startEdit() }
        Menu("Kind") {
            ForEach(DictionaryTerm.Kind.allCases, id: \.self) { k in
                Button(DictionaryRows.kindTitle(k)) { model.setKind(term.id, k) }
            }
        }
        if !term.soundsLike.isEmpty {
            Menu("Stop using a heard form") {
                ForEach(term.soundsLike, id: \.self) { form in Button("“\(form)”") { model.removeHeard(term.id, form) } }
            }
        }
        Button(term.pinned ? "Unpin" : "Pin") { model.pin(term.id, !term.pinned) }
        Divider()
        if term.state == .ignored { Button("Restore") { model.restore([term.id]) } } else { Button("Ignore") { model.ignore([term.id]) } }
        Button("Remove") { model.remove([term.id]) }
    }

    private func primary() {
        switch tab {
        case .new: model.accept([term.id])
        case .ignored: model.restore([term.id])
        default: startEdit()
        }
    }

    private func startEdit() {
        draft = term.text
        editing = true
        editFocused = true
    }

    private var accessibilityText: String {
        var parts = [term.text]
        if term.kind != .other { parts.append(DictionaryRows.kindTitle(term.kind)) }
        if let by = term.addedBy, by != DictionaryActor.personName { parts.append("added by \(by)") }
        if term.pinned { parts.append("pinned") }
        if !term.soundsLike.isEmpty { parts.append("heard as " + term.soundsLike.joined(separator: ", ")) }
        let facts = DictionaryRows.facts(term)
        if !facts.isEmpty { parts.append(facts) }
        return parts.joined(separator: ", ")
    }
}

/// One change by an agent: who, what, why, and Undo.
private struct ChangeRow: View {
    let change: SmartDictionary.Change
    let model: DictionaryModel
    let onOpenSession: (String) -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.textSecondary)
                .frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                HStack(spacing: 6) {
                    if let note = change.note { Text(note).foregroundStyle(Palette.textSecondary) }
                    if let reason = model.term(SmartDictionary.key(change.term))?.evidence.last?.note {
                        Text(reason).foregroundStyle(Palette.textSecondary)
                    }
                    Text(SessionsStyle.day(change.at)).foregroundStyle(Palette.textTertiary)
                }
                .font(.system(size: 12)).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let session = change.session {
                IconButton(symbol: "arrow.up.right.square", help: "Open the session") { onOpenSession(session) }
                    .opacity(hover ? 1 : 0)
            }
            Button("Undo") { model.undoAgent(change) }.buttonStyle(QuietButton())
                .help("Put the word back as it was before this change")
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover ? Palette.hover : .clear))
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title + (change.note.map { ", " + $0 } ?? ""))
        .accessibilityAction(named: "Undo") { model.undoAgent(change) }
    }

    private var title: String {
        switch change.action {
        case .added: return "\(change.by) added \(change.term)"
        case .updated: return "\(change.by) changed \(change.term)"
        case .ignored: return "\(change.by) ignored \(change.term)"
        case .corrected: return "\(change.by) fixed a transcript with \(change.term)"
        }
    }

    private var symbol: String {
        switch change.action {
        case .added: return "plus.circle"
        case .updated: return "pencil.circle"
        case .ignored: return "eye.slash"
        case .corrected: return "text.badge.checkmark"
        }
    }
}
