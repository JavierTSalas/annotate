import AnnotateCore
import SwiftUI

/// What writes the names, and whether it is done.
struct NamesFooter: View {
    let state: SessionsState
    private var worker: InsightsWorker { state.insights }

    var body: some View {
        Button {
            if let m = worker.waitsForYes { state.consent = ConsentRequest(model: m) } else { state.show(.settings(.sync)) }
        } label: {
            HStack(spacing: 9) {
                Group {
                    if case .running = worker.status { ProgressView().controlSize(.mini) } else {
                        Image(systemName: "sparkles").foregroundStyle(worker.model == .off ? Palette.textTertiary : Palette.coralText)
                    }
                }
                .frame(width: 18)
                Text(worker.statusText).font(.system(size: 12)).foregroundStyle(trouble ? Palette.coralText : Palette.textSecondary)
                    .lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 17).frame(minHeight: 42).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(worker.statusText + (worker.waitsForYes == nil ? ". Click for the settings." : ". Click to see what it sends."))
    }

    private var trouble: Bool {
        switch worker.status {
        case .failed, .blocked: return true
        default: return false
        }
    }
}
