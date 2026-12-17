import AnnotateCore
import AppKit

/// The menu bar item: the caret mark, outline or filled for the pen, and a
/// red dot with the elapsed time while recording. One glance shows both switches.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    nonisolated static let expiryKey = "expiryMs"
    nonisolated static let defaultExpiryMs: Int64 = 60_000
    /// Choices for "Ink fades after". Zero is never.
    private static let expiryChoices: [(title: String, ms: Int64)] = [
        ("30 seconds", 30_000), ("60 seconds", 60_000), ("2 minutes", 120_000),
        ("5 minutes", 300_000), ("Never", 0),
    ]

    private let controller: InkController
    private let session: SessionHost
    private let hotkeyDisplay: String
    private let onOpenSessions: () -> Void
    private let onQuit: () -> Void
    private let item: NSStatusItem
    private let menu = NSMenu()
    private var clockTimer: Timer?
    /// A start or stop is in flight.
    private var recordPending = false

    init(controller: InkController, session: SessionHost, hotkeyDisplay: String,
         onOpenSessions: @escaping () -> Void, onQuit: @escaping () -> Void) {
        self.controller = controller
        self.session = session
        self.hotkeyDisplay = hotkeyDisplay
        self.onOpenSessions = onOpenSessions
        self.onQuit = onQuit
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        if let button = item.button {
            button.imagePosition = .imageOnly
            button.setAccessibilityTitle("Annotate")
        }
        controller.observe { [weak self] change in
            if change == .pen || change == .mode { self?.refresh() }
        }
        refresh()
    }

    /// The saved ink lifetime in milliseconds. Zero is never.
    nonisolated static func savedExpiryMs() -> Int64 {
        guard let settings = try? AnnotateSettings.load() else { return defaultExpiryMs }
        return Int64(max(0, settings.expirySeconds)) * 1000
    }

    // MARK: Button

    /// Updates the icon and the recording clock. The app delegate calls it on session changes.
    func refresh() {
        updateButton()
        if session.isRecording, clockTimer == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateButton() }
            }
            t.tolerance = 0.1
            RunLoop.main.add(t, forMode: .common)
            clockTimer = t
        } else if !session.isRecording {
            clockTimer?.invalidate()
            clockTimer = nil
        }
    }

    private func updateButton() {
        guard let button = item.button else { return }
        let image = MarkIcon.image(filled: controller.penOn)
        if button.image !== image { button.image = image }

        guard let since = session.recordingSince else {
            if !button.title.isEmpty { button.title = "" }
            button.imagePosition = .imageOnly
            return
        }
        let size = NSFont.systemFontSize
        let title = NSMutableAttributedString(string: " ● ", attributes: [
            .font: NSFont.systemFont(ofSize: size - 3),
            .foregroundColor: Theme.recordRed,
            .baselineOffset: 1,
        ])
        title.append(NSAttributedString(string: RecordingClock.text(since: since), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ]))
        button.imagePosition = .imageLeading
        button.attributedTitle = title
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let recording = session.isRecording
        let record = menuItem(recording ? "Stop Recording" : "Start Recording", #selector(toggleRecording))
        if recordPending {
            record.title = recording ? "Stopping…" : "Starting…"
            record.isEnabled = false
        }
        menu.addItem(record)
        menu.addItem(.separator())

        let pen = menuItem("Pen", #selector(togglePen), key: "a")
        pen.keyEquivalentModifierMask = [.control, .option]
        pen.state = controller.penOn ? .on : .off
        if !hotkeyDisplay.isEmpty { pen.toolTip = "Shortcut: \(hotkeyDisplay)" }
        menu.addItem(pen)

        for (title, mode) in [("Whiteboard", CanvasMode.whiteboard), ("Playground", .playground)] {
            let entry = menuItem(title, #selector(chooseMode(_:)))
            entry.representedObject = mode.rawValue
            entry.state = controller.mode == mode ? .on : .off
            menu.addItem(entry)
        }
        menu.addItem(.separator())

        menu.addItem(menuItem("Sessions…", #selector(openSessions)))

        let settings = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        settings.submenu = settingsMenu()
        menu.addItem(settings)
        menu.addItem(.separator())

        menu.addItem(menuItem("About Annotate", #selector(about)))
        menu.addItem(menuItem("Quit Annotate", #selector(quit), key: "q"))
    }

    private func settingsMenu() -> NSMenu {
        let sub = NSMenu(title: "Settings")
        sub.autoenablesItems = false
        if AppHooks.openSettings != nil {
            sub.addItem(menuItem("Settings…", #selector(openSettings), key: ","))
            sub.addItem(.separator())
        }
        sub.addItem(.sectionHeader(title: "Ink fades after"))
        let current = controller.engine.config.expiryMs
        for choice in Self.expiryChoices {
            let entry = menuItem(choice.title, #selector(chooseExpiry(_:)))
            entry.representedObject = NSNumber(value: choice.ms)
            entry.state = current == choice.ms ? .on : .off
            sub.addItem(entry)
        }
        return sub
    }

    private func menuItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.target = self
        return entry
    }

    // MARK: Actions

    @objc private func toggleRecording() {
        guard !recordPending else { return }
        let starting = !session.isRecording
        recordPending = true
        Task { [weak self, session = self.session] in
            if starting { await session.startRecording() } else { await session.stopRecording() }
            self?.recordPending = false
            self?.refresh()
        }
    }

    @objc private func togglePen() {
        controller.togglePen(display: NSScreen.underPointer?.displayID)
    }

    @objc private func chooseMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = CanvasMode(rawValue: raw) else { return }
        // Choosing the current mode goes back to the screen.
        if controller.mode == mode {
            controller.setMode(.screen)
        } else {
            controller.setMode(mode, display: NSScreen.underPointer?.displayID)
        }
    }

    @objc private func chooseExpiry(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? NSNumber else { return }
        let ms = value.int64Value
        // The settings file is shared with the CLI and the settings window.
        var settings = (try? AnnotateSettings.load()) ?? AnnotateSettings()
        settings.expirySeconds = Int(ms / 1000)
        try? settings.save()
        controller.setExpiry(ms: ms)
    }

    @objc private func openSessions() { onOpenSessions() }

    @objc private func openSettings() { AppHooks.openSettings?() }

    @objc private func about() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func quit() { onQuit() }
}
