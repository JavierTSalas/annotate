import AnnotateCore
import AppKit
import os
import SwiftUI

/// An `NSHostingView` that takes the first click. Without it, the first click on a
/// window of a menu bar app only activates the app, and buttons seem dead.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Onboarding: nine steps in a 560 × 520 pt window, less than 60 s.
///
/// Workstream A calls `Onboarding.showIfNeeded()` at launch, and
/// `Onboarding.show()` from the menu.
@MainActor
enum Onboarding {
    /// Runs when the person presses "Start annotating". Workstream A sets it, for example to switch the pen on.
    static var onFinish: (@MainActor () -> Void)?

    private static var window: NSWindow?
    private static var model: OnboardingModel?

    /// The window color behind the view: `BrandTokens.surface`, in light and dark.
    static let background = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x17 / 255, alpha: 1)
            : .white
    }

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

    /// The app quits while onboarding shows, for example for an update. The next start resumes at its step.
    static func appWillQuit() { model?.appWillQuit() }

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
        // No appearance of its own: the window follows the app, light or dark.
        w.backgroundColor = Onboarding.background
        w.isMovableByWindowBackground = false
        w.isReleasedWhenClosed = false
        w.identifier = NSUserInterfaceItemIdentifier("annotate.onboarding")
        // Shows in the Space that the person looks at, also beside a full screen app.
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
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
        FrontHold.start(w)
    }
}

/// Keeps a new window in front for its first seconds.
///
/// Annotate is a menu bar app. When it starts from `open`, or after a restart,
/// macOS does not always make it the active app, and the window can come up
/// behind the windows of other apps. So the window starts above them, and
/// Annotate asks again to be the active app until the window is the key window.
@MainActor
enum FrontHold {
    /// The times of the checks, in seconds after the window shows.
    static let checks: [Double] = [0.3, 0.8, 1.6, 3.0]

    static func start(_ window: NSWindow) {
        // The pen has its own level for this window. See `WindowLift`.
        if !LiveApp.penOn { window.level = .floating }
        Task { @MainActor [weak window] in
            var last = 0.0
            for time in checks {
                try? await Task.sleep(for: .milliseconds(Int((time - last) * 1000)))
                last = time
                guard let window, window.isVisible else { return }
                if isInFront(window) { break }
                NSApplication.shared.activate()
                NSRunningApplication.current.activate(options: [])
                window.makeKeyAndOrderFront(nil)
                window.orderFrontRegardless()
            }
            guard let window, window.isVisible else { return }
            // Back to the level of the pen state. The window stays in front of its level.
            WindowLift.apply()
            if window.level == .floating { window.level = .normal }
            if !isInFront(window) { window.orderFrontRegardless() }
        }
    }

    /// True when the person can type into the window.
    static func isInFront(_ window: NSWindow) -> Bool {
        NSApplication.shared.isActive && window.isKeyWindow
    }
}
