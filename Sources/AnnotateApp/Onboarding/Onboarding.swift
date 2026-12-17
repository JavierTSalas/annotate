import AnnotateCore
import AppKit
import os
import SwiftUI

/// An `NSHostingView` that takes the first click. Without it, the first click on a
/// window of a menu bar app only activates the app, and buttons seem dead.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Onboarding: eight steps in a 560 × 520 pt window, less than 60 s.
///
/// Workstream A calls `Onboarding.showIfNeeded()` at launch, and
/// `Onboarding.show()` from the menu.
@MainActor
enum Onboarding {
    /// Runs when the person presses "Start annotating". Workstream A sets it, for example to switch the pen on.
    static var onFinish: (@MainActor () -> Void)?

    private static var window: NSWindow?
    private static var model: OnboardingModel?
    static let log = Logger(subsystem: "com.annotate.app", category: "onboarding")

    static var isVisible: Bool { window?.isVisible ?? false }

    /// Shows onboarding when it is not complete. Resumes at the saved step, for example after a restart.
    static func showIfNeeded() {
        let store = SettingsStore.shared
        PermissionCenter.shared.refresh()
        guard let flow = OnboardingFlow.resume(settings: store.settings, facts: PermissionCenter.shared.facts) else { return }
        present(flow)
    }

    /// Shows onboarding from a step, also when it is complete.
    static func show(from step: OnboardingStep = .draw) {
        var flow = OnboardingFlow(start: step, facts: PermissionCenter.shared.facts)
        flow.hasDrawn = step != .draw
        present(flow)
    }

    static func close() { window?.close() }

    /// The app is about to quit and start again. Onboarding resumes at its step.
    static func prepareForRestart() { model?.prepareForRestart() }

    /// Comes back in front, for example after a sign-in in the browser.
    static func bringToFront() {
        guard let window else { return }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private static func present(_ flow: OnboardingFlow) {
        if window != nil, let model {
            model.flow = flow
            bringToFront()
            return
        }
        let model = OnboardingModel(flow: flow)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
                         styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        // The first click works at once, also while another app is active.
        w.contentView = FirstClickHostingView(rootView: OnboardingView(model: model))
        w.setContentSize(NSSize(width: 560, height: 520))
        w.title = "Welcome to Annotate"
        w.titlebarAppearsTransparent = true
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = NSColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x17 / 255, alpha: 1)
        w.isMovableByWindowBackground = false
        w.isReleasedWhenClosed = false
        w.identifier = NSUserInterfaceItemIdentifier("annotate.onboarding")
        w.center()
        model.onClose = { [weak w] in w?.close() }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated {
                Onboarding.model?.windowClosed()
                Onboarding.window = nil
                Onboarding.model = nil
            }
        }
        window = w
        self.model = model
        // Stays clickable while the pen is live, for example in the hotkey step.
        WindowLift.track(w)
        bringToFront()
        model.started()
        // A menu bar app that starts from `open`, or after a restart, can come up behind other windows.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            bringToFront()
        }
    }
}
