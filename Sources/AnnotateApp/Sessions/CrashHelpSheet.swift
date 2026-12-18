import AnnotateCore
import SwiftUI

/// How Annotate saves a recording after a crash, and how two sessions become one.
///
/// Opens from "Learn More" on the crash notices and from the Combine With menu.
/// When `folder` is one of the two sessions around a crash, it offers to combine them.
struct CrashHelpSheet: View {
    let state: SessionsState
    let folder: URL?
    let onClose: () -> Void
    @State private var pair: (crashed: LibraryEntry, after: LibraryEntry)?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageTitle("Crashes and combining sessions",
                      detail: "A crash does not lose your recording, and two parts of one meeting can play as one.")
            Point(icon: "arrow.counterclockwise.circle",
                  title: "Annotate recovers the recording by itself",
                  text: "If Annotate or your Mac stops during a recording, the next launch repairs the file and closes the session. "
                      + "You keep the video up to the last second or two. If no video can be saved, you keep the audio. "
                      + "Then the transcript and the sync run as usual.")
            Point(icon: "rectangle.stack.badge.plus",
                  title: "Combine the parts into one session",
                  text: "Right-click a session and choose Combine With. The recordings play one after the other with no gap. "
                      + "Moments, the transcript and action items keep their times.")
            Point(icon: "arrow.uturn.backward.circle",
                  title: "Nothing is lost",
                  text: "The two sessions go to the Trash once the combined one is ready. Undo brings them back. "
                      + "Copies in Google Drive stay as they were.")
            if let pair {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Combine these two?").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                        Text("\(pair.crashed.displayTitle) (crashed) and \(pair.after.displayTitle)")
                            .font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
                        Button("Combine Now") {
                            onClose()
                            state.combine([pair.crashed, pair.after])
                        }
                        .buttonStyle(CoralButton(size: .large))
                        .disabled(state.isCombining)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack { Spacer(); Button("Done", action: onClose).buttonStyle(QuietButton(size: .large)).keyboardShortcut(.cancelAction) }
        }
        .padding(28)
        .frame(width: 520)
        .background(Palette.ground)
        .onExitCommand(perform: onClose)
        .task {
            guard let folder else { return }
            let found = await Task.detached(priority: .userInitiated) { SessionCombiner.crashPair(folder) }.value
            guard let found, let a = state.library.entry(found.crashed.lastPathComponent),
                  let b = state.library.entry(found.after.lastPathComponent) else { return }
            pair = (a, b)
        }
    }

    private struct Point: View {
        let icon: String
        let title: String
        let text: String

        var body: some View {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Palette.textSecondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    Text(text).font(.system(size: 13)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
