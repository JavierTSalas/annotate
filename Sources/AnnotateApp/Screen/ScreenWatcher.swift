import AnnotateCore
import AppKit

/// Writes `screen_changed` events while a session is open, and gives the
/// screen for each moment.
///
/// It polls every 2 s, off the main thread, only while a session is open and
/// the setting is on. A change must hold 1.5 s before it is saved, so a quick
/// Command-Tab does not fill the timeline.
@MainActor
final class ScreenWatcher {
    static let pollInterval: TimeInterval = 2

    private let session: SessionHost
    private let isEnabled: () -> Bool
    private var tracker = ScreenContextTracker(debounceMs: 1_500)
    private var trackedFolder: URL?
    private var timer: Timer?
    private var polling = false
    /// The last non-empty context, used when Annotate itself is in front.
    private(set) var last: ScreenContext?

    init(session: SessionHost, isEnabled: @escaping () -> Bool) {
        self.session = session
        self.isEnabled = isEnabled
    }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard isEnabled(), let store = session.liveStore, !polling else { return }
        if store.folder != trackedFolder {
            trackedFolder = store.folder
            tracker.reset()
        }
        polling = true
        Task { [weak self] in
            let screen = await ScreenProbe.current()
            guard let self else { return }
            self.polling = false
            guard let screen else { return }
            self.last = screen
            // The session may have ended, or started to end, while the probe ran.
            guard let store = self.session.liveStore, store.folder == self.trackedFolder else { return }
            let now = MonotonicClock.nowMs()
            if let change = self.tracker.observe(screen, at: now) {
                try? store.screenChanged(change, atMonotonicMs: now)
            }
        }
    }

    /// The screen at a pen-up, for the moment. Falls back to the last poll
    /// when Annotate is in front. Nil when the setting is off.
    func screenNow() async -> ScreenContext? {
        guard isEnabled() else { return nil }
        if let screen = await ScreenProbe.current() {
            last = screen
            return screen
        }
        return last
    }
}
