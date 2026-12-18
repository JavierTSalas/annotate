import AnnotateCore
import AppKit
import SwiftUI

/// The menu bar item: the A of the brand, outline when the pen is off and in its
/// gradient when the pen is live, with a dot and the elapsed time while recording.
/// A click opens a small panel in the onboarding look: record, the pen, Sessions.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let controller: InkController
    private let session: SessionHost
    private let onOpenSessions: () -> Void
    private let onQuit: () -> Void
    private let item: NSStatusItem
    private let popover = NSPopover()
    let model = StatusPanelModel()
    private var clockTimer: Timer?

    init(controller: InkController, session: SessionHost, hotkeyDisplay: String,
         onOpenSessions: @escaping () -> Void, onQuit: @escaping () -> Void) {
        self.controller = controller
        self.session = session
        self.onOpenSessions = onOpenSessions
        self.onQuit = onQuit
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        model.hotkey = hotkeyDisplay

        // Built once, so a click only shows it.
        let host = NSHostingController(rootView: StatusPanelView(model: model, actions: actions()))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = false
        popover.hasFullSizeContent = true
        popover.delegate = self

        if let button = item.button {
            button.imagePosition = .imageOnly
            button.setAccessibilityTitle("Annotate")
            button.target = self
            button.action = #selector(togglePanel)
            _ = button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        controller.observe { [weak self] change in
            if change == .pen || change == .mode { self?.refresh() }
        }
        refresh()
    }

    // MARK: Button

    /// Updates the icon and the recording clock. The app delegate calls it on session changes.
    func refresh() {
        updateButton()
        syncModel()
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
        let image = MarkIcon.image(filled: controller.penOn, recording: session.isRecording)
        if button.image !== image { button.image = image }

        guard let since = session.recordingSince else {
            if !button.title.isEmpty { button.title = "" }
            button.imagePosition = .imageOnly
            return
        }
        let size = NSFont.systemFontSize
        let title = NSAttributedString(string: " " + RecordingClock.text(since: since), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ])
        button.imagePosition = .imageLeading
        button.attributedTitle = title
    }

    // MARK: Panel

    @objc private func togglePanel() {
        if popover.isShown { return closePanel() }
        guard let button = item.button else { return }
        syncModel()
        popover.appearance = NSApp.appearance
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        button.highlight(true)
    }

    private func closePanel() {
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        item.button?.highlight(false)
    }

    private func syncModel() {
        if model.penOn != controller.penOn { model.penOn = controller.penOn }
        if model.mode != controller.mode { model.mode = controller.mode }
        if model.since != session.recordingSince { model.since = session.recordingSince }
        if model.moments != session.momentCount { model.moments = session.momentCount }
        let updates = DevUpdates.shared
        updates.refresh()
        if model.update != updates.offer { model.update = updates.offer }
        if model.updateProblem != updates.problem { model.updateProblem = updates.problem }
        if model.build != updates.installedText { model.build = updates.installedText }
    }

    /// The pen actions of the panel. A pen that goes live closes the panel: the ink covers the
    /// whole screen and the menu bar with it, so an open panel would lie under the ink, take no
    /// click, and the first stroke would start on it.
    static func penActions(controller: InkController, display: @escaping () -> CGDirectDisplayID?,
                           close: @escaping () -> Void) -> (toggle: () -> Void, setMode: (CanvasMode) -> Void) {
        (toggle: {
            controller.togglePen(display: display())
            if controller.penOn { close() }
        }, setMode: { mode in
            guard controller.mode != mode else { return }
            controller.setMode(mode, display: mode == .screen ? nil : display())
            if controller.penOn { close() }
        })
    }

    private func actions() -> StatusPanelActions {
        let pen = Self.penActions(controller: controller, display: { NSScreen.underPointer?.displayID },
                                  close: { [weak self] in self?.closePanel() })
        return StatusPanelActions(
            toggleRecording: { [weak self] in self?.toggleRecording() },
            togglePen: pen.toggle,
            setMode: pen.setMode,
            openSessions: { [weak self] in
                self?.closePanel()
                self?.onOpenSessions()
            },
            // The hook is read at the click: the settings bridge may set it after launch.
            openSettings: { [weak self] in
                self?.closePanel()
                AppHooks.openSettings?()
            },
            quit: { [weak self] in self?.onQuit() },
            installUpdate: { [weak self] in
                DevUpdates.shared.install()
                self?.syncModel()
            },
            close: { [weak self] in self?.closePanel() })
    }

    private func toggleRecording() {
        guard !model.pending else { return }
        let starting = !session.isRecording
        model.pending = true
        Task { [weak self, session = self.session] in
            if starting { await session.startRecording() } else { await session.stopRecording(reason: "menu") }
            self?.model.pending = false
            self?.refresh()
        }
    }
}
