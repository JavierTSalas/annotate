import AnnotateCore
import AppKit
import SwiftUI

/// The link of a fix, as the person reads it.
enum FixLink {
    /// "Fixed in 958e838" for a commit, "PR 70" for a pull request, "Issue 12" for an issue,
    /// else the host of the link. Text that is no link shows as it is.
    static func label(_ link: String) -> String {
        guard let url = url(link) else { return link.trimmingCharacters(in: .whitespacesAndNewlines) }
        let parts = url.pathComponents.filter { $0 != "/" }
        func after(_ names: Set<String>) -> String? {
            guard let i = parts.firstIndex(where: { names.contains($0.lowercased()) }), parts.indices.contains(i + 1) else { return nil }
            return parts[i + 1]
        }
        if let hash = after(["commit", "commits"]), hash.count >= 7, hash.allSatisfy(\.isHexDigit) {
            return "Fixed in " + hash.prefix(7).lowercased()
        }
        if let number = after(["pull", "pulls", "merge_requests"]), Int(number) != nil { return "PR " + number }
        if let number = after(["issues"]), Int(number) != nil { return "Issue " + number }
        let host = url.host ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The link to open. Only a web link opens: the text comes from an agent.
    static func url(_ link: String) -> URL? {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false else { return nil }
        return url
    }
}

/// A link of a fix as a chip. A click opens it in the browser.
struct FixLinkChip: View {
    let link: String
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    var body: some View {
        let label = FixLink.label(link)
        if let url = FixLink.url(link) {
            Button(action: press) { face(label, opens: true) }
                .buttonStyle(PressStyle())
                .help(url.absoluteString)
                .accessibilityLabel(label)
                .accessibilityHint("Opens the link")
        } else {
            face(label, opens: false)
        }
    }

    /// What a click does: it opens the link when it is a web link, and nothing else.
    func press() {
        if let url = FixLink.url(link) { open(url) }
    }

    private func face(_ label: String, opens: Bool) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            if opens { Image(systemName: "arrow.up.right").font(.system(size: 8.5, weight: .bold)).accessibilityHidden(true) }
        }
        .foregroundStyle(Palette.others)
        .padding(.horizontal, 9).frame(height: 22)
        .background(Capsule().fill(Palette.raised))
    }
}

/// The follow-ups of the summary. A line is open, or settled with who did it and the link of the fix.
/// An agent settles a line through the MCP server; the person settles one with a click.
struct FollowUps: View {
    let items: [FollowUp]
    /// Lines that changed since the last read. They show a coral edge for a moment.
    var fresh: Set<String> = []
    var toggle: (FollowUp) -> Void = { _ in }
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Follow-ups")
            Card(padding: 12) {
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(items) { item in
                        FollowUpRow(item: item, fresh: item.item.map(fresh.contains) ?? false, toggle: toggle, open: open)
                    }
                }
            }
        }
    }

    /// What became of a line, in words: "Done by Claude Code", "Won’t do". Nil for an open line.
    static func outcome(_ up: FollowUp) -> String? {
        guard up.isSettled else { return nil }
        let what = up.status == .done ? "Done" : WorkBoard.label(up.status)
        guard let by = up.by, !by.isEmpty else { return what }
        return what + " by " + (by == WorkBoard.me ? "you" : AgentLiveLine.label(client: by))
    }

    /// The state of a line for VoiceOver: "Open", or "Done by Claude Code, Fixed in 958e838".
    static func spoken(_ up: FollowUp) -> String {
        guard let outcome = outcome(up) else { return WorkBoard.label(up.status) }
        return [outcome, up.link.map(FixLink.label)].compactMap { $0 }.joined(separator: ", ")
    }
}

private struct FollowUpRow: View {
    let item: FollowUp
    let fresh: Bool
    let toggle: (FollowUp) -> Void
    let open: (URL) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Button { toggle(item) } label: { mark }
                .buttonStyle(PressStyle())
                .help(item.isSettled ? "Open it again" : "Mark as done")
                .accessibilityLabel(item.text)
                .accessibilityValue(FollowUps.spoken(item))
                .accessibilityHint(item.isSettled ? "Opens it again" : "Marks it as done")
            VStack(alignment: .leading, spacing: 5) {
                Text(item.text).font(.system(size: 13))
                    .foregroundStyle(item.isSettled ? Palette.textSecondary : Palette.text)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if let outcome = FollowUps.outcome(item) {
                    FlowLayout(spacing: 6) {
                        if let link = item.link { FixLinkChip(link: link, open: open) }
                        Text(outcome).font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary).frame(height: 22)
                    }
                    if let note = item.note, !note.isEmpty {
                        Text(note).font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.leading, fresh ? 8 : 0)
        .overlay(alignment: .leading) {
            if fresh { Capsule().fill(Palette.coral).frame(width: 2).accessibilityHidden(true) }
        }
    }

    /// The ring of an open line, the check of a done one. The click area is larger than the mark.
    private var mark: some View {
        Group {
            switch item.status {
            case .done:
                Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(Palette.others)
            case .wontDo:
                Image(systemName: "minus.circle.fill").font(.system(size: 13)).foregroundStyle(Palette.textTertiary)
            case .open, .inProgress:
                Circle().strokeBorder(Palette.coralText, lineWidth: 1.5).frame(width: 11, height: 11)
            }
        }
        .frame(width: 16, height: 16)
        .contentShape(Rectangle().inset(by: -4))
    }
}
