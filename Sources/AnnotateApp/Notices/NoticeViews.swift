import AnnotateCore
import SwiftUI

/// The banners that show inside the window, when it is in front: the same words and buttons as the banner.
struct NoticeToasts: View {
    let state: SessionsState
    @State private var center = NoticeCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let toast = center.toast {
                NoticeToastRow(toast: toast, center: center)
                    .padding(.top, 14).padding(.trailing, 16)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(reduceMotion ? nil : BrandTokens.easeOut, value: center.toast)
    }
}

private struct NoticeToastRow: View {
    let toast: NoticeCenter.Toast
    let center: NoticeCenter

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: NoticeSymbols.symbol(toast.notice.kind)).font(.system(size: 14, weight: .medium))
                .foregroundStyle(NoticeSymbols.isProblem(toast.notice.kind) ? Palette.coralText : Palette.coral)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(toast.notice.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                if !toast.notice.body.isEmpty {
                    Text(toast.notice.body).font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).lineLimit(2)
                }
            }
            ForEach(toast.notice.actions, id: \.id) { action in
                Button(action.title) {
                    center.closeToast()
                    center.perform(action.id, folder: toast.folder)
                }
                .buttonStyle(QuietButton())
            }
            Button { center.closeToast() } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textTertiary)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 9)
        .frame(maxWidth: 420, alignment: .leading)
        .floating(radius: 12, line: Palette.stroke, shadow: 0.2, blur: 16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(toast.notice.line)
    }
}

/// The symbol of each kind of notice.
enum NoticeSymbols {
    static func symbol(_ kind: NoticeKind) -> String {
        switch kind {
        case .recordingStarted: return "record.circle"
        case .recordingEnded: return "checkmark.circle.fill"
        case .transcriptReady: return "text.quote"
        case .syncDone: return "checkmark.icloud"
        case .syncFailed: return "exclamationmark.icloud"
        case .agentFinished: return "person.wave.2"
        case .newWords: return "character.book.closed"
        }
    }

    static func isProblem(_ kind: NoticeKind) -> Bool { kind == .syncFailed }
}
