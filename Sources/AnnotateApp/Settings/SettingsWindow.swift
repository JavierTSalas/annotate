import AnnotateCore
import AppKit
import SwiftUI

/// The settings. They are pages of the one window, in its sidebar.
@MainActor
enum SettingsWindow {
    enum Pane: String, CaseIterable, Hashable, Sendable {
        case general, recording, meetings, ai, sync, permissions

        var title: String {
            switch self {
            case .general: return "General"
            case .recording: return "Recording"
            case .meetings: return "Meetings"
            case .ai: return "Smart Search"
            case .sync: return "Sessions & Drive"
            case .permissions: return "Permissions"
            }
        }

        /// One line under the title.
        var detail: String {
            switch self {
            case .general: return "The pen, the ink and the look of Annotate."
            case .recording: return "What a recording keeps, and how it turns into words."
            case .meetings: return "What happens when a call starts and when it ends."
            case .ai: return "Find a session by what was said. On this Mac, or with the AI provider that you pick."
            case .sync: return "Where sessions live, and the copy in Google Drive."
            case .permissions: return "What macOS lets Annotate see and hear."
            }
        }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .recording: return "record.circle"
            case .meetings: return "video"
            case .ai: return "sparkle.magnifyingglass"
            case .sync: return "cloud"
            case .permissions: return "hand.raised"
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

    var body: some View {
        VStack(spacing: 0) {
            HeaderRow(line: false) { WindowButtonsSpace(); Spacer() }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    PageTitle(pane.title, detail: pane.detail)
                    SettingsPaneView(pane: pane, store: state.settings, state: state)
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, 32).padding(.top, 8).padding(.bottom, 48)
                .frame(maxWidth: .infinity)
            }
            .id(pane)
            .fills()
        }
        .background(Palette.ground, ignoresSafeAreaEdges: [])
    }
}
