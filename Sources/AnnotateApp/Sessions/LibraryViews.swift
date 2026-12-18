import AnnotateCore
import AppKit
import SwiftUI

/// The library over the whole page: every session by day, with its picture, its
/// name, and who was there. One switch shows the meetings only, with the invites.
struct LibraryPage: View {
    @Bindable var state: SessionsState

    private var model: LibraryModel { state.library }

    var body: some View {
        VStack(spacing: 0) {
            // The title, the count and the switch in one row: what the list shows, and how to change it.
            HeaderRow(line: false, inColumn: true) {
                ViewThatFits(in: .horizontal) {
                    headline(detail: true)
                    headline(detail: false)
                }
                Spacer(minLength: 8)
                if model.organizer.scope != .all || !model.query.isEmpty {
                    Button { state.library.showEverything() } label: { Label("Show everything", systemImage: "xmark") }
                        .buttonStyle(QuietButton())
                }
            }
            if model.loaded, model.allEntries.isEmpty, model.comingUp.isEmpty, !model.meetingsOnly {
                WelcomeCards(state: state)
            } else {
                list
            }
        }
        .background(Palette.ground, ignoresSafeAreaEdges: [])
    }

    private func headline(detail withDetail: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(BrandTokens.title).tracking(-22 * 0.015).foregroundStyle(Palette.text).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            if withDetail {
                Text(model.loaded ? detail : " ").font(.system(size: 13)).foregroundStyle(Palette.textSecondary).lineLimit(1).fixedSize()
            }
            switcher.alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                .padding(.leading, 6)
        }
    }

    /// Everything, or the meetings only, beside the title that it changes.
    private var switcher: some View {
        SegmentedSwitch(options: [(false, "Everything", nil, nil), (true, "Meetings", "video", model.meetingCount)],
                        selection: Binding(get: { model.meetingsOnly }, set: { model.meetingsOnly = $0 }))
            .fixedSize()
            .guideTarget(.meetings, state)
    }

    private var title: String {
        if !model.query.isEmpty { return "“\(model.query)”" }
        if model.meetingsOnly { return model.organizer.scope == .all ? "Meetings" : "Meetings · " + model.organizer.scope.title }
        return model.organizer.scope.title
    }

    private var detail: String {
        let n = model.visible.count
        if model.meetingsOnly, model.corrected == nil {
            // The same number as on the switch, and what it is made of.
            let all = model.meetingCount, next = model.comingUp.count
            return (["\(all) meeting\(all == 1 ? "" : "s")"] + (n < all ? ["\(n) recorded"] : [])
                    + (next > 0 ? ["\(next) coming up"] : [])).joined(separator: " · ")
        }
        let base = "\(n) session\(n == 1 ? "" : "s")"
        if let c = model.corrected { return base + " for “\(c)”" }
        return base
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    // The order of the list, just above it at the right.
                    HStack {
                        Spacer()
                        SortMenu(model: model)
                    }
                    .padding(.horizontal, 12)
                    if model.meetingsOnly { CalendarNotice(model: state.calendar).padding(.bottom, 6) }
                    if !model.comingUp.isEmpty { comingUp }
                    if model.loaded && model.groups.isEmpty && model.short.isEmpty { empty }
                    ForEach(model.groups, id: \.day) { group in
                        if !group.day.isEmpty { SectionTitle(group.day).padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 4) }
                        ForEach(group.items) { item in row(item) }
                    }
                    if !model.short.isEmpty { ShortClips(state: state) }
                }
                .padding(.top, 8).padding(.bottom, 40)
                .pageColumn(innerPadding: 12)
            }
            // A new list is a new scroll view, at its top. Kept in place, a list that was scrolled
            // far down lays out every row on the way.
            .id(model.listNumber)
            .onChange(of: model.selection) { _, id in if let id { proxy.scrollTo(id) } }
        }
        .fills()
        .accessibilityLabel("Sessions")
    }

    @ViewBuilder private func row(_ item: LibraryItem) -> some View {
        switch item {
        case .session(let hit): SessionRow(hit: hit, state: state).id(item.id)
        case .invite(let invite): InviteRow(item: invite, state: state).id(item.id)
        }
    }

    /// The next meetings: all of them in Meetings, and only those of the next hours in the whole library.
    @ViewBuilder private var comingUp: some View {
        let soon = model.comingUp.filter { model.meetingsOnly || $0.start.date.timeIntervalSinceNow < 12 * 3600 }
        let rows = model.meetingsOnly ? Array(soon.prefix(6)) : Array(soon.prefix(2))
        if !rows.isEmpty {
            SectionTitle("Coming up").padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
            ForEach(rows) { InviteRow(item: $0, state: state).id($0.id) }
            if soon.count > rows.count, model.meetingsOnly {
                Button("\(soon.count - rows.count) more in the calendar") { state.show(.calendar) }
                    .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.coralText)
                    .padding(.horizontal, 12).padding(.vertical, 6)
            }
        }
    }

    private var empty: some View {
        EmptyMessage(symbol: model.query.isEmpty ? "tray" : "magnifyingglass",
                     title: model.query.isEmpty ? (model.meetingsOnly ? "No meetings yet" : "Nothing here yet") : "Nothing matches",
                     detail: model.query.isEmpty
                        ? (model.meetingsOnly ? "Record a call, or connect your calendar, and it shows here." : "Choose another group at the left.")
                        : "Try one word that someone said, a name, or a word that was on the screen.")
            .frame(maxWidth: .infinity).padding(.top, 60)
    }
}

/// Connect the calendar, or why it does not answer. Nothing when it works.
struct CalendarNotice: View {
    let model: CalendarModel

    var body: some View {
        switch model.agendaStatus {
        case .notConnected:
            Card {
                HStack(spacing: 14) {
                    Image(systemName: "calendar.badge.plus").font(.system(size: 20)).foregroundStyle(Palette.coralText).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("See every meeting here").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                        Text("Your calendar gives each call its name and its people.").font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer()
                    Button("Connect Google Calendar") { model.connect() }.buttonStyle(CoralButton())
                }
            }
        case .locked:
            // Connected already: one OK, not a new sign-in.
            Card {
                HStack(spacing: 14) {
                    Image(systemName: "lock").font(.system(size: 20)).foregroundStyle(Palette.coralText).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(GoogleSignInState.needsOKText).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                        Text("Your calendar is connected. After your OK, new meetings show here again.")
                            .font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer()
                    Button("Allow") { model.allow() }.buttonStyle(CoralButton()).disabled(model.asking)
                }
            }
        case .failed(let why):
            Label(why, systemImage: "wifi.slash").font(.system(size: 13)).foregroundStyle(Palette.textSecondary).padding(.horizontal, 12)
        default: EmptyView()
        }
    }
}

/// Short tests and mistakes, folded away. One click shows them, one moves them to the Trash.
struct ShortClips: View {
    @Bindable var state: SessionsState
    @State private var asking = false
    private var model: LibraryModel { state.library }

    var body: some View {
        let n = model.short.count
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Button { model.showShort.toggle() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).rotationEffect(.degrees(model.showShort ? 90 : 0))
                        Text("\(n) short clip\(n == 1 ? "" : "s")").font(.system(size: 13, weight: .medium))
                        if !model.showShort { Text("hidden").font(.system(size: 13)).foregroundStyle(Palette.textTertiary) }
                    }
                    .foregroundStyle(Palette.textSecondary).padding(.vertical, 8).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Shorter than \(model.hideShorterThanMs / 1000) seconds, or empty. Change it in Settings › Sessions & Drive.")
                .accessibilityValue(model.showShort ? "Open" : "Closed")
                Spacer()
                if model.showShort { Button("Move all to Trash…") { asking = true }.buttonStyle(QuietButton()) }
            }
            .padding(.horizontal, 12)
            if model.showShort {
                ForEach(model.short, id: \.entry.id) { SessionRow(hit: $0, state: state).id($0.entry.id).opacity(0.8) }
            }
        }
        .padding(.top, 18)
        .confirmationDialog("Move \(n) short clip\(n == 1 ? "" : "s") to the Trash?", isPresented: $asking) {
            Button("Move to Trash", role: .destructive) { state.moveToTrash(model.short.map(\.entry)) }
        } message: {
            Text("You can put them back from the Trash. Copies in Google Drive stay.")
        }
    }
}

struct SortMenu: View {
    @Bindable var model: LibraryModel

    var body: some View {
        Menu {
            Picker("Sort", selection: $model.organizer.sort) {
                ForEach(LibraryOrganizer.Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 5) {
                Text(model.organizer.sort.rawValue).font(.system(size: 13, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(Palette.textSecondary)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().frame(height: 30)
        .help("Sort").accessibilityLabel("Sort: \(model.organizer.sort.rawValue)")
    }
}

/// One session: its picture, its name, one line about it, and the facts.
struct SessionRow: View {
    let hit: LibraryHit
    let state: SessionsState
    @State private var hover = false
    @State private var sharing = false

    private var e: LibraryEntry { hit.entry }
    private var selected: Bool { state.library.selection == e.id }
    private var words: [String] { state.library.query.isEmpty ? [] : SearchQuery(state.library.corrected ?? state.library.query).highlights }

    var body: some View {
        HStack(spacing: 16) {
            Poster(entry: e).frame(width: 120, height: 75).overlay(alignment: .bottomTrailing) { length }
            VStack(alignment: .leading, spacing: 4) {
                titleLine
                if let line = secondLine { line }
                facts
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ground))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { open() }
        .contextMenu { SessionMenu(entry: e, state: state) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sentence)
        .accessibilityAddTraits(traits)
        .accessibilityAction(.default, open)
        .accessibilityAction(named: "Copy for an AI agent") { SessionActions.copyForAgent(e) }
        .accessibilityAction(named: "Copy file path") { SessionActions.copyPath(e) }
    }

    private func open() { Task { await state.open(id: e.id, atMs: hit.offsetMs) } }

    private var ground: Color {
        if selected { return Palette.selection }
        return hover ? Palette.hover : Color.clear
    }

    private var traits: AccessibilityTraits { selected ? [.isButton, .isSelected] : .isButton }

    @ViewBuilder private var length: some View {
        if let ms = e.durationMs, ms > 0, e.hasRecording || e.recordingElsewhere == true {
            Text(SessionsStyle.clock(ms)).font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.black.opacity(0.72))).padding(5)
        }
    }

    private var titleLine: some View {
        HStack(spacing: 6) {
            if state.library.isPinned(e.id) {
                Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(Palette.coralText).accessibilityLabel("Pinned")
            }
            Text(Highlighter.mark(e.displayTitle, words: words)).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.text).lineLimit(1).help(titleHelp)
            if e.isDemo == true { Chip(text: "Demo", strong: false) }
            if e.keptFromAI == true {
                Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(Palette.textTertiary)
                    .help("No AI service gets the text of this session").accessibilityLabel("Kept away from AI services")
            }
            source
        }
    }

    /// Where the name comes from, when Annotate wrote it.
    @ViewBuilder private var source: some View {
        if state.insights.current == e.id {
            Text("Naming…").font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
        }
    }

    /// The title, and where it comes from when Annotate wrote it.
    private var titleHelp: String {
        guard let why = e.titleSource.explanation, e.titleSource != .time else { return e.displayTitle }
        return "\(e.displayTitle)\n\(why)"
    }

    /// The match while searching, else what it was about.
    private var secondLine: AnyView? {
        if !words.isEmpty, let snippet = hit.snippet, hit.place != .title {
            return AnyView(HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let ms = hit.offsetMs { Text(SessionsStyle.clock(ms)).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(Palette.coralText) }
                Text(Highlighter.mark(snippet, words: words)).font(.system(size: 13)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                if hit.matches > 1 { Text("+\(hit.matches - 1) more").font(.system(size: 12)).foregroundStyle(Palette.textTertiary).fixedSize() }
            })
        }
        return e.subtitle.map { AnyView(Text($0).font(.system(size: 13)).foregroundStyle(Palette.textSecondary).lineLimit(1).help($0)) }
    }

    /// In a narrow row the name of the call service goes, so that no fact is cut in the middle.
    private var facts: some View {
        ViewThatFits(in: .horizontal) {
            factLine(provider: true)
            factLine(provider: false)
        }
    }

    private func factLine(provider: Bool) -> some View {
        HStack(spacing: 6) {
            Text(SessionsStyle.time(e.startedAt))
            if provider, let p = e.meetingProvider { Text("·"); Text(p) }
            if e.moments > 0 { Text("·"); Text("\(e.moments) moment\(e.moments == 1 ? "" : "s")") }
            if e.openItems > 0 { Text("·"); Text("\(e.openItems) to-do\(e.openItems == 1 ? "" : "s")").foregroundStyle(Palette.coralText) }
            if e.recordingElsewhere == true { Text("·"); Image(systemName: "icloud"); Text("In Drive") }
            if e.sync.state == .failed { Text("·"); Text("Sync failed").foregroundStyle(Palette.coralText) }
        }
        .font(.system(size: 12)).foregroundStyle(Palette.textTertiary).lineLimit(1)
    }

    @ViewBuilder private var trailing: some View {
        if hover || sharing {
            HStack(spacing: 2) {
                IconButton(symbol: state.library.isPinned(e.id) ? "pin.slash" : "pin", help: state.library.isPinned(e.id) ? "Unpin" : "Pin") { state.library.togglePin(e.id) }
                IconButton(symbol: "folder", help: "Copy file path") { SessionActions.copyPath(e); state.say("Copied the file path") }
                IconButton(symbol: "square.and.arrow.up", help: "Share") { sharing = true }
                    .popover(isPresented: $sharing, arrowEdge: .bottom) {
                        SharePanel(entry: e, onConnect: { sharing = false; state.sheet = .agents }) { sharing = false }
                    }
            }
        } else if !e.people.isEmpty {
            HStack(spacing: 8) {
                Text(SessionFacts.names(e.people, limit: 1)).font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                PeopleStack(people: e.people, limit: 3, size: 24)
            }
            .help(e.people.map(\.shortLabel).joined(separator: ", "))
        }
    }

    private var sentence: String {
        var out = [e.displayTitle, e.startedAt.date.formatted(date: .long, time: .shortened)]
        if e.isDemo == true { out.append("demo") }
        if let ms = e.durationMs { out.append(SessionsStyle.length(ms)) }
        if !e.people.isEmpty { out.append("with " + SessionFacts.names(e.people)) }
        if e.moments > 0 { out.append("\(e.moments) moment\(e.moments == 1 ? "" : "s")") }
        if !words.isEmpty, let s = hit.snippet { out.append(s) }
        return out.joined(separator: ", ")
    }
}

/// A meeting of the calendar with no recording: it is next, or it went by.
struct InviteRow: View {
    let item: CalendarItem
    let state: SessionsState
    @State private var hover = false

    private var next: Bool { item.end.date > Date() }
    private var selected: Bool { state.library.selection == item.id }

    var body: some View {
        HStack(spacing: 16) {
            day
            facts
            Spacer(minLength: 8)
            if hover, next, let url = item.joinURL.flatMap(URL.init(string:)) {
                Button("Join") { NSWorkspace.shared.open(url) }.buttonStyle(QuietButton())
            }
            if !item.people.isEmpty {
                Text(SessionFacts.names(item.people, limit: 1)).font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                PeopleStack(people: item.people, limit: 3, size: 24)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? Palette.selection : hover ? Palette.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: open)
        .popover(isPresented: Binding(get: { state.invite?.id == item.id && state.page == .library }, set: { if !$0 { state.invite = nil } }), arrowEdge: .bottom) {
            InviteCard(item: item, state: state)
        }
        .contextMenu {
            Button("Copy Invite") { copyToClipboard(MeetingCalendar.inviteText(item)); state.say("Copied the invite") }
            if let url = item.joinURL.flatMap(URL.init(string:)) { Button("Join") { NSWorkspace.shared.open(url) } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
    }

    private var day: some View {
        let weekday = item.start.date.formatted(.dateTime.weekday(.abbreviated)), number = item.start.date.formatted(.dateTime.day())
        return VStack(spacing: 1) {
            Text(weekday).font(.system(size: 12, weight: .semibold)).foregroundStyle(next ? Palette.coralText : Palette.textTertiary)
            Text(number).font(.system(size: 24, weight: .semibold)).foregroundStyle(Palette.text)
        }
        .frame(width: 120, height: 60)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.hairline))
        .accessibilityHidden(true)
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(next ? Palette.text : Palette.textSecondary).lineLimit(1).help(item.title)
            Text(line).font(.system(size: 12.5)).foregroundStyle(Palette.textTertiary)
        }
    }

    private var line: String {
        let from = item.start.date.formatted(date: .omitted, time: .shortened), to = item.end.date.formatted(date: .omitted, time: .shortened)
        var parts: [String] = ["\(from) – \(to)"]
        if !next { parts.append("Not recorded") } else if item.answer == "needsAction" { parts.append("You have not answered") }
        return parts.joined(separator: "  ·  ")
    }

    private var spoken: String {
        let state: String = next ? "Coming up" : "Not recorded", when: String = item.start.date.formatted(date: .long, time: .shortened)
        let with: String = item.people.isEmpty ? "" : ", with " + SessionFacts.names(item.people)
        return "\(state): \(item.title), \(when)\(with)"
    }

    private func open() { Task { await state.open(id: item.id) } }
}

/// The invite: when, who answered what, and what to do with it.
struct InviteCard: View {
    let item: CalendarItem
    let state: SessionsState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                Text("\(item.start.date.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())) – \(item.end.date.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
                if !item.isRecorded, item.end.date <= Date() {
                    Text("Not recorded").font(.system(size: 12)).foregroundStyle(Palette.textTertiary)
                }
            }
            if !item.people.isEmpty { VStack(alignment: .leading, spacing: 9) { PeopleRows(people: item.people) } }
            HStack(spacing: 8) {
                if let id = item.sessionIds.first {
                    Button("Open the recording") { state.openFromCalendar(id) }.buttonStyle(CoralButton())
                } else if item.end.date > Date(), let url = item.joinURL.flatMap(URL.init(string:)) {
                    Button("Join") { NSWorkspace.shared.open(url) }.buttonStyle(CoralButton())
                }
                Button("Copy invite") { copyToClipboard(MeetingCalendar.inviteText(item)); state.say("Copied the invite") }.buttonStyle(QuietButton())
            }
        }
        .padding(18).frame(width: 340, alignment: .leading)
        .background(Palette.surface)
    }
}
