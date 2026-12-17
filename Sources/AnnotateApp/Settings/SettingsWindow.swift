import AnnotateCore
import AppKit
import SwiftUI

/// The Settings window: toolbar tabs, as in the system apps.
///
/// Workstream A calls `SettingsWindow.show()` from the menu.
@MainActor
enum SettingsWindow {
    enum Pane: String, CaseIterable {
        case general, recording, meetings, sync, permissions

        var title: String {
            switch self {
            case .general: return "General"
            case .recording: return "Recording"
            case .meetings: return "Meetings"
            case .sync: return "Sessions"
            case .permissions: return "Permissions"
            }
        }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .recording: return "record.circle"
            case .meetings: return "video"
            case .sync: return "externaldrive.badge.icloud"
            case .permissions: return "hand.raised"
            }
        }
    }

    private static var window: NSWindow?
    private static var tabs: NSTabViewController?

    /// Signs in to Google for Drive sync. Workstream C sets it. Returns the account name.
    static var connectGoogleDrive: (@MainActor () async throws -> String?)?

    static var isVisible: Bool { window?.isVisible ?? false }

    /// Shows the window, or brings it to the front. Opens `pane` when given.
    static func show(_ pane: Pane? = nil) {
        if window == nil { makeWindow() }
        if let pane, let tabs, let i = Pane.allCases.firstIndex(of: pane) { tabs.selectedTabViewItemIndex = i }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    static func close() { window?.close() }

    private static func makeWindow() {
        let store = SettingsStore.shared
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.canPropagateSelectedChildViewControllerTitle = true
        for pane in Pane.allCases {
            let host = NSHostingController(rootView: SettingsPaneView(pane: pane, store: store))
            host.sizingOptions = [.preferredContentSize]
            host.title = pane.title
            let item = NSTabViewItem(viewController: host)
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
            tabs.addTabViewItem(item)
        }
        let w = NSWindow(contentViewController: tabs)
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.toolbarStyle = .preference
        w.identifier = NSUserInterfaceItemIdentifier("annotate.settings")
        w.setFrameAutosaveName("AnnotateSettings")
        w.center()
        window = w
        self.tabs = tabs
        WindowLift.track(w)
    }
}
