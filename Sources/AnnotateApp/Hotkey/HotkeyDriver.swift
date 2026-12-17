import AnnotateCore
import AppKit
import Carbon.HIToolbox

/// Runs the hotkey gesture: it feeds `HotkeyGesture` with key events, time
/// and the pointer, and acts on its actions with the ink controller and the
/// wheel. Main thread only.
///
/// Key-down switches the pen on before anything else, so the pen is live
/// within one event. While the key is down a 120 Hz timer reads the pointer,
/// so a flick selects before the wheel ever draws. A one-shot timer opens
/// the wheel at the hold threshold.
@MainActor
final class HotkeyDriver {
    /// Ids of the hotkeys. Esc and the undo keys exist only while the pen is live.
    private enum ID {
        static let main = HotkeyCenter.mainID
        static let escape: UInt32 = 2
        static let undo: UInt32 = 3
        static let redo: UInt32 = 4
    }

    private static let escapeCombo = HotkeyCenter.Combo(
        keyCode: UInt32(kVK_Escape), modifiers: 0, display: "⎋")
    private static let undoCombo = HotkeyCenter.Combo(
        keyCode: UInt32(kVK_ANSI_Z), modifiers: UInt32(cmdKey), display: "⌘Z")
    private static let redoCombo = HotkeyCenter.Combo(
        keyCode: UInt32(kVK_ANSI_Z), modifiers: UInt32(cmdKey | shiftKey), display: "⇧⌘Z")

    /// The pointer poll rate while the key is down.
    private static let pollInterval: TimeInterval = 1.0 / 120

    let controller: InkController
    let wheel: WheelWindow
    let center: HotkeyCenter

    private(set) var gesture = HotkeyGesture(config: .init(layout: Theme.wheelLayout))
    private(set) var combo = HotkeyCenter.defaultCombo
    /// True while Esc, ⌘Z and ⇧⌘Z are registered.
    private(set) var penKeysRegistered = false

    private var pollTimer: Timer?
    private var wakeTimer: Timer?
    private var lastPointer: NSPoint?
    private var observer: UUID?

    init(controller: InkController, wheel: WheelWindow, center: HotkeyCenter) {
        self.controller = controller
        self.wheel = wheel
        self.center = center
        observer = controller.observe { [weak self] change in
            if change == .pen { self?.syncPenKeys() }
        }
    }

    /// What the menu shows for the main combo.
    var comboDisplay: String { combo.display }

    var isKeyDown: Bool { gesture.isKeyDown }
    var isWheelOpen: Bool { gesture.isWheelOpen }

    // MARK: Start

    /// Registers the main combo. Returns false when another app holds it.
    @discardableResult
    func start(combo: HotkeyCenter.Combo = HotkeyCenter.defaultCombo) -> Bool {
        self.combo = combo
        let ok = center.register(combo, id: ID.main,
                                 onPress: { [weak self] in self?.keyDown(at: NSEvent.mouseLocation, live: true) },
                                 onRelease: { [weak self] in self?.keyUp(at: NSEvent.mouseLocation) })
        syncPenKeys()
        return ok
    }

    func stop() {
        stopTimers()
        center.unregister(id: ID.main)
        setPenKeys(false)
        if gesture.isKeyDown { run(gesture.escape()) }
        gesture = HotkeyGesture(config: gesture.config)
    }

    // MARK: Simulation, for tests, the benchmark and the CLI

    /// A key-down at a point in screen coordinates (y up). The hold timer
    /// runs as usual. The pointer is not polled: call `simulatePointer`.
    func simulateKeyDown(at point: NSPoint) { keyDown(at: point, live: false) }

    func simulateKeyUp(at point: NSPoint) { keyUp(at: point) }

    func simulatePointer(_ point: NSPoint) {
        guard gesture.isKeyDown else { return }
        pointer(point)
    }

    /// Runs the hold threshold now, so the wheel opens at once.
    func forceTick() {
        wakeTimer?.invalidate()
        wakeTimer = nil
        run(gesture.tick(at: MonotonicClock.nowMs() + gesture.config.holdMs))
    }

    // MARK: Key events

    /// `live` polls the real pointer. Simulated key-downs leave it alone.
    private func keyDown(at point: NSPoint, live: Bool) {
        // Auto-repeat and a second press while held change nothing.
        guard !gesture.isKeyDown else { return }
        lastPointer = point
        let actions = gesture.keyDown(at: MonotonicClock.nowMs(), penOn: controller.penOn,
                                      x: Double(point.x), y: Double(point.y))
        // The pen first: it is the action on the latency budget.
        run(actions, at: point)
        if live { startPolling() }
        scheduleWake()
    }

    private func keyUp(at point: NSPoint) {
        stopTimers()
        guard gesture.isKeyDown else { return }
        // A flick that the poll has not seen yet still counts.
        pointer(point)
        run(gesture.keyUp(at: MonotonicClock.nowMs(), x: Double(point.x), y: Double(point.y)))
        lastPointer = nil
    }

    private func pointer(_ point: NSPoint) {
        guard point != lastPointer else { return }
        lastPointer = point
        run(gesture.pointer(at: MonotonicClock.nowMs(), x: Double(point.x), y: Double(point.y)))
        // A flick ends the gesture early. Key-up arrives later and does nothing.
        if !gesture.isWheelOpen, gesture.nextWakeMs == nil { stopTimers() }
    }

    private func escape() {
        if gesture.isKeyDown {
            stopTimers()
            run(gesture.escape())
        }
        if controller.penOn { controller.setPen(false) }
    }

    // MARK: Timers

    private func startPolling() {
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func poll() {
        guard gesture.isKeyDown else { return stopTimers() }
        pointer(NSEvent.mouseLocation)
    }

    private func scheduleWake() {
        wakeTimer?.invalidate()
        wakeTimer = nil
        guard let wake = gesture.nextWakeMs else { return }
        let delay = max(0, Double(wake - MonotonicClock.nowMs()) / 1000)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.wake() }
        }
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
        wakeTimer = timer
    }

    private func wake() {
        wakeTimer = nil
        run(gesture.tick(at: MonotonicClock.nowMs()))
        // Millisecond rounding can wake a hair early. Try again if so.
        if gesture.nextWakeMs != nil { scheduleWake() }
    }

    private func stopTimers() {
        pollTimer?.invalidate()
        pollTimer = nil
        wakeTimer?.invalidate()
        wakeTimer = nil
    }

    // MARK: Actions

    /// `point` is the key-down point. It picks the display for the pen.
    private func run(_ actions: [HotkeyGesture.Action], at point: NSPoint? = nil) {
        for action in actions {
            switch action {
            case .penOn:
                controller.setPen(true, display: display(at: point))
            case .penOff:
                controller.setPen(false)
            case .showWheel(let x, let y):
                wheel.show(at: NSPoint(x: x, y: y))
            case .highlight(let item):
                wheel.highlight(item)
            case .hideWheel:
                wheel.hide()
            case .select(let item):
                select(item, at: point)
            case .cancel:
                break
            }
        }
    }

    private func select(_ item: WheelItem, at point: NSPoint?) {
        switch item {
        case .pencil: controller.setTool(.pencil, display: display(at: point))
        case .eraser: controller.setTool(.eraser, display: display(at: point))
        case .undo: controller.undo()
        case .redo: controller.redo()
        case .clearAll: controller.clearAll()
        }
    }

    /// The display under a point, or the one under the pointer.
    private func display(at point: NSPoint?) -> CGDirectDisplayID? {
        if let point, let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) {
            return screen.displayID
        }
        return NSScreen.underPointer?.displayID
    }

    // MARK: Pen keys

    /// Esc, ⌘Z and ⇧⌘Z belong to the pen while it is live, and to the apps
    /// below otherwise.
    private func syncPenKeys() { setPenKeys(controller.penOn) }

    private func setPenKeys(_ on: Bool) {
        guard on != penKeysRegistered else { return }
        penKeysRegistered = on
        if on {
            center.register(Self.escapeCombo, id: ID.escape,
                            onPress: { [weak self] in self?.escape() }, onRelease: {})
            center.register(Self.undoCombo, id: ID.undo,
                            onPress: { [weak self] in self?.controller.undo() }, onRelease: {})
            center.register(Self.redoCombo, id: ID.redo,
                            onPress: { [weak self] in self?.controller.redo() }, onRelease: {})
        } else {
            center.unregister(id: ID.escape)
            center.unregister(id: ID.undo)
            center.unregister(id: ID.redo)
        }
    }
}
