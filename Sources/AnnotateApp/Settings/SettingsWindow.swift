import AnnotateCore
import AppKit
import SwiftUI

/// The settings. They are pages of the one window, in its sidebar.
@MainActor
enum SettingsWindow {
    enum Pane: String, CaseIterable, Hashable, Sendable {
        case general, recording, notices, meetings, sync, ai, agents, permissions, updates

        var title: String {
            switch self {
            case .general: return "General"
            case .recording: return "Recording"
            case .notices: return "Sounds & banners"
            case .meetings: return "Meetings"
            case .sync: return "Sessions & Drive"
            case .ai: return "Smart search"
            case .agents: return "Agents"
            case .permissions: return "Permissions"
            case .updates: return "Updates"
            }
        }

        /// One line under the title.
        var detail: String {
            switch self {
            case .general: return "The pen, the ink and the look of Annotate."
            case .recording: return "What a recording keeps, and how it turns into words."
            case .notices: return "How Annotate tells you that a recording starts, ends or needs you."
            case .meetings: return "What happens when a call starts and when it ends."
            case .sync: return "Where sessions live, and the copy in Google Drive."
            case .ai: return "Find a session by what was said. On this Mac, or with the AI provider that you pick."
            case .agents: return "Let your own AI agent read your sessions and work on them."
            case .permissions: return "What macOS lets Annotate see and hear."
            case .updates: return "New builds of the main line, ready on one click."
            }
        }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .recording: return "record.circle"
            case .notices: return "bell"
            case .meetings: return "video"
            case .sync: return "cloud"
            case .ai: return "text.magnifyingglass"
            case .agents: return "person.wave.2"
            case .permissions: return "hand.raised"
            case .updates: return "arrow.down.circle"
            }
        }
    }

    /// Signs in to Google for Drive sync. Returns the account name.
    static var connectGoogleDrive: (@MainActor () async throws -> String?)?

    /// Opens the window on a settings page.
    static func show(_ pane: Pane? = nil) {
        SessionsWindow.show(root: MainMenu.shared.sessionsRoot?() ?? SettingsStore.shared.settings.sessionsRootURL)
        guard let state = SessionsWindow.shared?.state else { return }
        if let pane { state.show(.settings(pane)) } else if case .settings = state.page, !state.isSessionOpen {} else { state.show(.settings(.general)) }
    }
}

/// One settings page: the title, then the cards.
struct SettingsPage: View {
    let pane: SettingsWindow.Pane
    let state: SessionsState
    /// True while the page is scrolled down. The header then shows its line, so that a title
    /// cut at that edge reads as a page that scrolls and not as a fault.
    @State private var scrolled = false

    /// The width of the cards.
    static let column: CGFloat = 640

    var body: some View {
        VStack(spacing: 0) {
            // The title stays in the top row, as on the other pages. The cards scroll below it.
            HeaderRow(line: scrolled, inColumn: true, column: Self.column + 2 * SessionsMetrics.inset) {
                PageHeading(pane.title)
                Spacer()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    PageDetail(pane.detail)
                    SettingsPaneView(pane: pane, store: state.settings, state: state)
                }
                .frame(maxWidth: Self.column, alignment: .leading)
                // The room under the last card: with 48 the General page was 21 points too high
                // for the window at its first size, and scrolled by that little.
                .padding(.horizontal, SessionsMetrics.inset).padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 0.5 } action: { _, now in scrolled = now }
            .id(pane)
            .fills()
        }
        .background(Palette.ground, ignoresSafeAreaEdges: [])
    }
}
