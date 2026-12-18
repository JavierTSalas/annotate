import AnnotateCapture
import AppKit

/// Keeps the windows that Annotate opens during a recording in the video.
///
/// The filter of a recording names the windows of Annotate that stay in the video when it is
/// made (see `CaptureWindows`). A menu, a popover, a sheet or a new window that opens later
/// is missing from the video until the filter is built again. The keeper looks at the windows
/// of the app five times a second while a recording runs, and asks for a new filter when one
/// shows that the filter does not keep. The bar, the wheel and the coach stay out.
@MainActor
final class CaptureWindowKeeper {
    struct Hooks {
        /// The windows of the app that show now.
        var visible: () -> Set<CGWindowID>
        /// The windows to leave out of the video, as they are now.
        var chrome: () -> Set<CGWindowID>
        /// Builds the filter again without the chrome. Gives the windows of the app that the
        /// new filter keeps, or nil when it failed.
        var rebuild: (Set<CGWindowID>) async -> Set<CGWindowID>?
    }

    private let hooks: Hooks
    private(set) var watch: CaptureWindowWatch
    private var busy = false
    private var timer: Timer?
    /// How many filters the keeper asked for.
    private(set) var rebuilds = 0

    /// - Parameter kept: the windows of the app that the filter of the recording keeps at its start.
    init(kept: Set<CGWindowID>, hooks: Hooks) {
        watch = CaptureWindowWatch(known: kept)
        self.hooks = hooks
    }

    /// The windows of this app that show, by their window number.
    static func visibleWindows() -> Set<CGWindowID> {
        Set(NSApp.windows.filter { $0.isVisible && $0.windowNumber > 0 }.map { CGWindowID($0.windowNumber) })
    }

    func start(every interval: TimeInterval = 0.2) {
        stop()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.check() }
        }
        timer.tolerance = interval / 4
        // Common modes: a menu runs its own loop, and the timer must fire while it is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// One look at the windows. True when it asked for a new filter.
    @discardableResult
    func check() async -> Bool {
        guard !busy else { return false }
        let chrome = hooks.chrome()
        let missing = watch.missing(visible: hooks.visible(), chrome: chrome)
        guard !missing.isEmpty else { return false }
        busy = true
        defer { busy = false }
        rebuilds += 1
        let kept = await hooks.rebuild(chrome)
        watch.built(for: missing, kept: kept)
        return true
    }
}
