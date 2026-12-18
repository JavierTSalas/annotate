import AnnotateCore
import SwiftUI

/// Smart search in the sidebar: who writes, and the state. "Smart search · Codex · up to date".
struct NamesFooter: View {
    let state: SessionsState
    private var worker: InsightsWorker { state.insights }

    var body: some View {
        Button {
            if worker.waitsForYes, let ask = worker.consentRequest() { state.consent = ask } else { state.show(.settings(.ai)) }
        } label: {
            HStack(spacing: 9) {
                Group {
                    if case .running = worker.status { ProgressView().controlSize(.mini) } else {
                        Image(systemName: "text.magnifyingglass").foregroundStyle(worker.model == .off ? Palette.textTertiary : Palette.coralText)
                    }
                }
                .frame(width: 18)
                status
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 17).frame(minHeight: 42).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(worker.statusText + (worker.waitsForYes ? ". Click to see what it sends." : ". Click for the settings."))
        .accessibilityLabel(worker.statusText)
        .accessibilityHint(worker.waitsForYes ? "Shows what smart search would send, and where." : "Opens the settings of smart search.")
    }

    /// "Smart search", and its state on a line of its own. A message of another shape stays whole.
    @ViewBuilder private var status: some View {
        let parts = worker.statusText.components(separatedBy: " · ")
        if parts.count > 2, !trouble {
            VStack(alignment: .leading, spacing: 1) {
                Text(parts[0]).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.text)
                Text(parts.dropFirst().joined(separator: " · ")).font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
        } else {
            Text(worker.statusText).font(.system(size: 12)).foregroundStyle(trouble ? Palette.coralText : Palette.textSecondary)
                .lineLimit(2).multilineTextAlignment(.leading)
        }
    }

    private var trouble: Bool {
        switch worker.status {
        case .failed, .blocked: return true
        default: return false
        }
    }
}
