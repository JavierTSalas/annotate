import AnnotateCore
import AppKit
import SwiftUI

/// One thing to do with a session, with its shortcut.
struct ShareAction: Identifiable {
    let id: String
    let title: String
    var detail: String?
    let symbol: String
    var keys: String?
    /// Says "Copied" after the click and keeps the menu open for a moment.
    var copies = false
    let run: @MainActor (LibraryEntry) -> Void

    @MainActor static func forAgents() -> [ShareAction] {
        [.init(id: "agent", title: "Copy for an AI agent", detail: "Its words and screenshots", symbol: "terminal",
               keys: "⇧⌘C", copies: true) { SessionActions.copyForAgent($0) },
         .init(id: "path", title: "Copy file path", detail: "For an agent on this Mac", symbol: "folder",
               keys: "⌥⌘C", copies: true) { SessionActions.copyPath($0) }]
    }

    @MainActor static func forPeople(_ e: LibraryEntry) -> [ShareAction] {
        var out: [ShareAction] = []
        if SessionActions.link(e).map({ !$0.isFileURL }) == true {
            out.append(.init(id: "link", title: "Copy link", detail: "Opens in Google Drive", symbol: "link", copies: true) { SessionActions.copyLink($0) })
        }
        out.append(.init(id: "notes", title: "Copy notes", detail: "Summary, people and follow-ups", symbol: "doc.text", copies: true) { SessionActions.copyNotes($0) })
        if e.hasTranscript {
            out.append(.init(id: "transcript", title: "Copy transcript", symbol: "text.quote", copies: true) { SessionActions.copyTranscript($0) })
        }
        return out
    }

    @MainActor static func files(_ e: LibraryEntry) -> [ShareAction] {
        var out: [ShareAction] = [.init(id: "finder", title: "Show in Finder", symbol: "macwindow") { SessionActions.showInFinder($0) }]
        if SessionActions.link(e) != nil { out.append(.init(id: "drive", title: "Open in Google Drive", symbol: "arrow.up.forward.app") { SessionActions.openInDrive($0) }) }
        if e.hasReviewPage { out.append(.init(id: "page", title: "Open in the browser", symbol: "safari") { SessionActions.openReviewPage($0) }) }
        return out
    }
}

/// The Share button and its panel: for an agent, for people, and the files.
struct ShareButton: View {
    let entry: LibraryEntry
    let onConnect: () -> Void
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: { Label("Share", systemImage: "square.and.arrow.up") }
            .buttonStyle(CoralButton())
            .help("Copy or share this session")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                SharePanel(entry: entry, onConnect: { open = false; onConnect() }) { open = false }
            }
    }
}

struct SharePanel: View {
    let entry: LibraryEntry
    let onConnect: () -> Void
    let onClose: () -> Void
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            heading("For your AI agent")
            ForEach(ShareAction.forAgents()) { row($0) }
            row(.init(id: "connect", title: "Connect your agent…", detail: "So that it finds sessions by itself", symbol: "app.connected.to.app.below.fill") { _ in onConnect() })
            heading("For people")
            ForEach(ShareAction.forPeople(entry)) { row($0) }
            SystemShareRow(entry: entry)
            heading("Files")
            ForEach(ShareAction.files(entry)) { row($0) }
        }
        .padding(8)
        .frame(width: 316)
        .background(Palette.surface)
    }

    private func heading(_ text: String) -> some View {
        SectionTitle(text).padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
    }

    private func row(_ a: ShareAction) -> some View {
        ShareRow(action: a, copied: copied == a.id) {
            a.run(entry)
            guard a.copies else { if a.id != "connect" { onClose() }; return }
            copied = a.id
            Task {
                try? await Task.sleep(for: .seconds(0.9))
                if copied == a.id { onClose() }
            }
        }
    }
}

struct ShareRow: View {
    let action: ShareAction
    let copied: Bool
    let onClick: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: onClick) {
            HStack(spacing: 10) {
                Image(systemName: copied ? "checkmark" : action.symbol).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(copied ? Palette.others : Palette.textSecondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(copied ? "Copied" : action.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text)
                    if let detail = action.detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary) }
                }
                Spacer(minLength: 4)
                if let keys = action.keys { KeyHint(keys) }
            }
            .padding(.horizontal, 10).frame(height: action.detail == nil ? 32 : 44)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? Palette.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .accessibilityLabel(copied ? "Copied" : action.title)
    }
}

/// "More…": the share sheet of macOS, with Mail, Messages, AirDrop and the rest.
private struct SystemShareRow: View {
    let entry: LibraryEntry
    @State private var anchor: NSView?

    var body: some View {
        ShareRow(action: .init(id: "more", title: "Mail, Messages, AirDrop…", symbol: "ellipsis.circle") { _ in }, copied: false) {
            guard let anchor else { return }
            NSSharingServicePicker(items: SessionActions.shareItems(entry)).show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxX)
        }
        .background(AnchorView { anchor = $0 })
    }
}

private struct AnchorView: NSViewRepresentable {
    let onMake: (NSView) -> Void
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onMake(view) }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// The right-click menu of a session.
struct SessionMenu: View {
    let entry: LibraryEntry
    let state: SessionsState

    var body: some View {
        Button("Open") { Task { await state.open(id: entry.id) } }
        Button(state.library.isPinned(entry.id) ? "Unpin" : "Pin") { state.library.togglePin(entry.id) }
        Divider()
        ForEach(ShareAction.forAgents()) { a in Button(a.title) { a.run(entry); state.say("Copied") } }
        ForEach(ShareAction.forPeople(entry)) { a in Button(a.title) { a.run(entry); state.say("Copied") } }
        Divider()
        ForEach(ShareAction.files(entry)) { a in Button(a.title) { a.run(entry) } }
        if state.insights.model != .off, !entry.isEmpty {
            Divider()
            Button("Write the Name Again") { state.writeAgain(entry) }
        }
        if !entry.isEmpty {
            Toggle("Keep Away from AI Services", isOn: Binding(get: { entry.keptFromAI == true }, set: { state.keepFromAI($0, entry) }))
        }
        let others = state.combineCandidates(for: entry)
        if !others.isEmpty {
            Divider()
            Menu("Combine With") {
                ForEach(others) { other in
                    Button("\(other.displayTitle) · \(Self.when(other.startedAt))") { state.combine([entry, other]) }
                }
                Divider()
                Button("How Combining Works…") { state.sheet = .crashHelp(entry.folder) }
            }
            .disabled(state.isCombining)
            .help("Join two sessions into one that plays with no gap. The two go to the Trash, and Undo brings them back.")
        }
        Divider()
        Button("Move to Trash", role: .destructive) { state.moveToTrash([entry]) }
    }

    private static func when(_ stamp: UTCStamp) -> String {
        stamp.date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
