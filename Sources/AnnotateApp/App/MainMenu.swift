import AnnotateCore
import AppKit

/// The menu bar of the app while it is in front: Annotate, File, Edit, View
/// and Window, as a Mac app has them. The status item stays the quick way in.
@MainActor
final class MainMenu: NSObject, NSMenuItemValidation {
    static let shared = MainMenu()

    /// The sessions folder, for Window > Sessions and the Dock icon.
    var sessionsRoot: (() -> URL?)?
    /// Starts or stops a recording. Nil hides the item.
    var toggleRecording: (() -> Void)?
    var isRecording: (() -> Bool)?

    func install() {
        let main = NSMenu()
        main.addItem(submenu("Annotate", appMenu()))
        main.addItem(submenu("File", fileMenu()))
        main.addItem(submenu("Edit", editMenu()))
        main.addItem(submenu("View", viewMenu()))
        let window = windowMenu()
        main.addItem(submenu("Window", window))
        let help = helpMenu()
        main.addItem(submenu("Help", help))
        NSApp.helpMenu = help
        NSApp.mainMenu = main
        NSApp.windowsMenu = window
    }

    // MARK: Menus

    private func appMenu() -> NSMenu {
        let m = NSMenu(title: "Annotate")
        m.addItem(item("About Annotate", #selector(about)))
        m.addItem(.separator())
        m.addItem(item("Settings…", #selector(openSettings), key: ","))
        m.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        m.addItem(services)
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Hide Annotate", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        let others = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        m.addItem(others)
        m.addItem(NSMenuItem(title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""))
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Quit Annotate", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return m
    }

    private func fileMenu() -> NSMenu {
        let m = NSMenu(title: "File")
        let record = item("Start Recording", #selector(recordAction), key: "r")
        record.keyEquivalentModifierMask = [.command, .shift]
        record.identifier = NSUserInterfaceItemIdentifier("record")
        m.addItem(record)
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        return m
    }

    private func editMenu() -> NSMenu {
        let m = NSMenu(title: "Edit")
        m.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        m.addItem(redo)
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        m.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        m.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        m.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        return m
    }

    private func viewMenu() -> NSMenu {
        let m = NSMenu(title: "View")
        let sidebar = item("Hide Sidebar", #selector(toggleSidebar), key: "s")
        sidebar.keyEquivalentModifierMask = [.command, .control]
        sidebar.identifier = NSUserInterfaceItemIdentifier("sidebar")
        let search = item("Search Everything…", #selector(search), key: "k")
        m.addItem(search)
        m.addItem(.separator())
        m.addItem(sidebar)
        let transcript = item("Hide Side Panel", #selector(toggleTranscript), key: "t")
        transcript.keyEquivalentModifierMask = [.command, .option]
        transcript.identifier = NSUserInterfaceItemIdentifier("transcript")
        m.addItem(transcript)
        m.addItem(.separator())
        let appearance = NSMenu(title: "Appearance")
        for (title, mode) in [("Automatic", AnnotateSettings.Appearance.system), ("Light", .light), ("Dark", .dark)] {
            let entry = item(title, #selector(chooseAppearance(_:)))
            entry.representedObject = mode.rawValue
            appearance.addItem(entry)
        }
        m.addItem(submenu("Appearance", appearance))
        m.addItem(.separator())
        let full = NSMenuItem(title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        full.keyEquivalentModifierMask = [.command, .control]
        m.addItem(full)
        return m
    }

    private func windowMenu() -> NSMenu {
        let m = NSMenu(title: "Window")
        m.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        m.addItem(NSMenuItem(title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""))
        m.addItem(.separator())
        m.addItem(item("Annotate", #selector(openSessions), key: "0"))
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: ""))
        return m
    }

    private func helpMenu() -> NSMenu {
        let m = NSMenu(title: "Help")
        m.addItem(item("Annotate Guide", #selector(showGuide)))
        m.addItem(item("Connect Your AI Agent…", #selector(connectAgent)))
        return m
    }

    /// The Dock icon's menu, below the list of windows.
    func dockMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(item("Sessions", #selector(openSessions)))
        if toggleRecording != nil {
            m.addItem(item(isRecording?() == true ? "Stop Recording" : "Start Recording", #selector(recordAction)))
        }
        m.addItem(item("Settings…", #selector(openSettings)))
        return m
    }

    private func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.submenu = menu
        return entry
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.target = self
        return entry
    }

    // MARK: Actions

    @objc func openSessions() {
        guard let root = sessionsRoot?() else { return }
        AppHooks.openSessions?(root)
    }

    @objc private func showGuide() {
        openSessions()
        SessionsWindow.shared?.state.guide = Guide()
    }

    @objc private func connectAgent() {
        openSessions()
        SessionsWindow.shared?.state.sheet = .agents
    }

    @objc private func openSettings() { AppHooks.openSettings?() }

    @objc private func about() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func recordAction() { toggleRecording?() }

    @objc private func search() {
        openSessions()
        SessionsWindow.shared?.state.openSearch()
    }

    @objc private func toggleSidebar() { SessionsWindow.shared?.state.showSidebar.toggle() }

    @objc private func toggleTranscript() { SessionsWindow.shared?.state.showTranscript.toggle() }

    @objc private func chooseAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = AnnotateSettings.Appearance(rawValue: raw) else { return }
        SettingsStore.shared.update { $0.appearance = mode }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let sessions = SessionsWindow.shared
        let sessionsKey = sessions?.window?.isKeyWindow == true
        switch menuItem.action {
        case #selector(toggleSidebar):
            menuItem.title = sessions?.state.showSidebar == false ? "Show Sidebar" : "Hide Sidebar"
            return sessionsKey
        case #selector(toggleTranscript):
            menuItem.title = sessions?.state.showTranscript == false ? "Show Side Panel" : "Hide Side Panel"
            return sessionsKey
        case #selector(chooseAppearance(_:)):
            menuItem.state = (menuItem.representedObject as? String) == SettingsStore.shared.settings.appearance.rawValue ? .on : .off
            return true
        case #selector(recordAction):
            menuItem.title = isRecording?() == true ? "Stop Recording" : "Start Recording"
            return toggleRecording != nil
        case #selector(openSessions):
            return sessionsRoot?() != nil
        default:
            return true
        }
    }
}
