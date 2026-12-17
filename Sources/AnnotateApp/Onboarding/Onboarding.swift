import AnnotateCore
import AppKit
import os
import SwiftUI

/// An `NSHostingView` that takes the first click. Without it, the first click on a
/// window of a menu bar app only activates the app, and buttons seem dead.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Onboarding: a full-window page of the main window, with the sidebar hidden and the
/// step card in the middle. There is no second window.
///
/// The app calls `Onboarding.showIfNeeded()` at launch, and `Onboarding.show()` from
/// Settings. Finish, Skip, `close()` and a close of the main window end the page, and
/// the library shows.
@MainActor
enum Onboarding {
    /// Runs when the person presses "Start annotating". Workstream A sets it, for example to switch the pen on.
    static var onFinish: (@MainActor () -> Void)?

    private static var model: OnboardingModel?

    /// The color behind the page: `BrandTokens.surface`, in light and dark.
    static let background = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x17 / 255, alpha: 1)
            : .white
    }

    static let log = Logger(subsystem: "com.annotate.app", category: "onboarding")

    /// True while the page shows in the main window.
    static var isVisible: Bool {
        guard let model, let main = SessionsWindow.shared else { return false }
        return main.state.onboarding === model && main.window?.isVisible == true
    }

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

    /// Ends the page and shows the library, as a close of the old window did:
    /// onboarding does not come back at the next start.
    static func close() { dismiss() }

    /// The app is about to quit and start again. Onboarding resumes at its step.
    static func prepareForRestart() { model?.prepareForRestart() }

    /// The main window comes back in front, for example after a sign-in in the browser.
    static func bringToFront() {
        guard model != nil, let window = SessionsWindow.shared?.window else { return }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private static func present(_ flow: OnboardingFlow) {
        if let model, isVisible {
            model.flow = flow
            bringToFront()
            return
        }
        if model != nil { dismiss() }
        SessionsWindow.show(root: MainMenu.shared.sessionsRoot?() ?? SettingsStore.shared.settings.sessionsRootURL)
        guard let main = SessionsWindow.shared, let window = main.window else { return }
        let model = OnboardingModel(flow: flow)
        model.onClose = { Onboarding.dismiss() }
        self.model = model
        attach(model, to: main.state)
        // Stays clickable while the pen is live, for example in the hotkey step.
        WindowLift.track(window)
        bringToFront()
        model.started()
        FrontHold.start(window)
    }

    /// The main window closed while the page showed: "not now".
    static func mainWindowWillClose() { dismiss() }

    /// Ends the page once, for Finish, Skip, `close()` and a closed window.
    private static func dismiss() {
        guard let model else { return }
        self.model = nil
        model.windowClosed()
        guard let main = SessionsWindow.shared else { return }
        if let window = main.window { WindowLift.untrack(window) }
        detach(from: main.state)
    }

    /// Puts the page over the window of `state`: the sidebar and the pages stay built
    /// under it, hidden. The tests call it with a state of their own.
    static func attach(_ model: OnboardingModel, to state: SessionsState) {
        if state.isSessionOpen { state.closeSession() }
        if state.search.isOpen { state.closeSearch() }
        state.guide = nil
        state.stopInkTour()
        state.onboarding = model
    }

    /// The page lifts away, the library shows, and the ink tour brings the sidebar in.
    static func detach(from state: SessionsState) {
        let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(calm ? nil : .easeOut(duration: 0.32)) {
            state.onboarding = nil
            state.show(.library)
        }
        state.startInkTour()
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
