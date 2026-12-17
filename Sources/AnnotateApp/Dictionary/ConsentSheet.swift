import AnnotateCore
import SwiftUI

/// A provider that sends text off this Mac, and what it wants to write. The sheet says the
/// facts of this provider; the yes is for this provider and this destination only.
struct ConsentRequest: Identifiable, Equatable {
    let id = UUID()
    var provider: AIProviderID
    /// Where the text goes, as `AIProvider.destination` says it.
    var destination: String
    var privacyLine: String
    /// One session, for "Write again". Nil for the setting.
    var only: LibraryEntry?

    var label: String { provider.label }
}

/// The question before any text leaves this Mac, with the facts next to it.
///
/// "Cancel" is the default for Return and Esc. Only the named button starts something.
struct ConsentSheet: View {
    let request: ConsentRequest
    let state: SessionsState
    @State private var scope = AIConsent.Scope.newSessions

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageTitle("This sends text off your Mac",
                      detail: "Smart search with \(request.label) writes better names and keywords. For that, \(request.label) must read your sessions.")
            Card(padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    fact("text.quote", "What goes", "The words that were said, names of people, window titles, and the text that Annotate read from the screen. "
                         + "Text on the screen can hold private data of other people, such as a contact list or an email.")
                    line
                    fact("arrow.up.right", "Where it goes", "To \(request.destination). \(request.privacyLine)")
                    line
                    fact("lock", "What is not sent", "Sound, video and screenshots.")
                }
            }
            if let e = request.only {
                Text("Only this session: “\(e.displayTitle)”").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle("Which sessions")
                    SegmentedSwitch(options: [(AIConsent.Scope.newSessions, "New sessions only", nil, nil), (.allSessions, all, nil, nil)], selection: $scope)
                    Text(scope == .newSessions ? "Sessions that you already have stay here." : waiting)
                        .font(.system(size: 12)).foregroundStyle(Palette.textTertiary)
                }
            }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { state.consent = nil }.buttonStyle(QuietButton(size: .large)).keyboardShortcut(.defaultAction)
                Button(request.only == nil ? "Turn on with \(request.label)" : "Send this session to \(request.label)") { state.agree(request, scope: scope) }
                    .buttonStyle(CoralButton(size: .large))
            }
        }
        .padding(28)
        .frame(width: 540)
        .background(Palette.ground)
        .onExitCommand { state.consent = nil }
    }

    private var total: Int { state.library.library.entries.filter { !$0.isEmpty && $0.keptFromAI != true }.count }
    private var all: String { total == 1 ? "Your 1 session too" : "All \(total) sessions too" }
    private var waiting: String {
        let n = state.insights.waitingForProvider()
        let to = request.label
        return n == 0 ? "None of them needs a name now." : n == 1 ? "1 older session goes to \(to) now." : "\(n) older sessions go to \(to) now, one by one."
    }

    private var line: some View { Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, 48) }

    private func fact(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.coralText).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text)
                Text(text).font(.system(size: 13)).lineSpacing(2).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }
}
