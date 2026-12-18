import AnnotateCore
import AppKit

/// The one owner of the ink state in the app.
///
/// It drives `AnnotationEngine` and acts on its effects: it redraws, asks for
/// frames, commits moments and runs the expiry timer. It holds no rule of its
/// own. Views and controls call it and observe it. Main thread only.
@MainActor
final class InkController {
    enum Change: Sendable {
        /// The strokes, the live stroke or the eraser preview changed.
        case ink
        /// The ink expired. Views fade out what they show.
        case expired
        case pen
        case tool
        case mode
        /// The display that holds the pen and the ink changed.
        case display
        /// The color or the width of the ink changed.
        case style
    }

    private(set) var engine: AnnotationEngine
    let session: SessionHost
    /// Monotonic milliseconds. Tests replace it.
    var clock: () -> Int64 = MonotonicClock.nowMs

    /// Samples of the stroke under the pen, with times from its pen-down.
    private(set) var live: [InkPoint] = []
    private var liveStartedAt: Int64 = 0
    /// Strokes that the eraser under the pen touches. They show dimmed until pen-up.
    private(set) var erasing: Set<Int> = []
    /// The display that holds the pen and the ink.
    private(set) var display: CGDirectDisplayID?
    /// The color and the width of the ink. All ink follows a change at once: the strokes
    /// on screen, the stroke under the pen and the frames of a recording.
    var style = InkStyle.standard {
        didSet { if style != oldValue { notify(.style) } }
    }

    private var observers: [UUID: (Change) -> Void] = [:]
    private var timer: Timer?
    /// Every effect, newest last. Tests and `status` read it.
    private(set) var effectCount = 0

    init(config: AnnotationEngine.Config = .init(), session: SessionHost) {
        self.engine = AnnotationEngine(config: config)
        self.session = session
    }

    // MARK: Observation

    @discardableResult
    func observe(_ handler: @escaping (Change) -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) { observers[id] = nil }

    private func notify(_ change: Change) {
        for handler in observers.values { handler(change) }
    }

    // MARK: State

    var penOn: Bool { engine.penArmed }
    var tool: Tool { engine.tool }
    var mode: CanvasMode { engine.mode }
    var strokes: [Stroke] { engine.document.strokes }
    var canUndo: Bool { engine.document.canUndo }
    var canRedo: Bool { engine.document.canRedo }
    var isDrawing: Bool { engine.penDown }

    /// Milliseconds until the ink fades and the pen switches off.
    var expiresInMs: Int64? {
        engine.expiresAtMs.map { max(0, $0 - clock()) }
    }

    // MARK: Commands

    func setPen(_ on: Bool, display newDisplay: CGDirectDisplayID? = nil) {
        if on, let newDisplay { moveInk(to: newDisplay) }
        if !on { cancelLiveStroke() }
        apply(engine.setPen(armed: on, at: clock()))
    }

    func togglePen(display: CGDirectDisplayID? = nil) { setPen(!penOn, display: display) }

    /// Chooses a tool. Choosing a tool also switches the pen on.
    func setTool(_ tool: Tool, display: CGDirectDisplayID? = nil) {
        if engine.tool != tool {
            cancelLiveStroke()
            engine.setTool(tool)
            notify(.tool)
        }
        if !penOn { setPen(true, display: display) }
    }

    func undo() { apply(engine.undo(at: clock())) }
    func redo() { apply(engine.redo(at: clock())) }

    /// Clear all of the bar, the wheel and `annotate clear`. On the screen the pen goes off with
    /// the ink (`AnnotationEngine.clearAllAndRelease`).
    func clearAll() {
        cancelLiveStroke()
        apply(engine.clearAllAndRelease(at: clock()))
    }

    func setMode(_ mode: CanvasMode, display newDisplay: CGDirectDisplayID? = nil) {
        cancelLiveStroke()
        apply(engine.setMode(mode, at: clock()))
        // Whiteboard and playground exist while the pen is live.
        if mode != .screen, !penOn { setPen(true, display: newDisplay) }
    }

    func setExpiry(ms: Int64) {
        engine.config.expiryMs = ms
        session.config = engine.config
        reschedule()
        notify(.pen)
    }

    /// Display width divided by height, for the eraser radius.
    func setAspect(_ aspect: Double) {
        guard aspect.isFinite, aspect > 0 else { return }
        engine.config.aspect = aspect
    }

    // MARK: Strokes

    /// Pen-down on a display. Returns false when the pen is off.
    @discardableResult
    func beginStroke(_ point: InkPoint, display: CGDirectDisplayID) -> Bool {
        guard penOn, !engine.penDown else { return false }
        moveInk(to: display)
        let now = clock()
        liveStartedAt = now
        live = [InkPoint(x: point.x, y: point.y, t: 0)]
        erasing = []
        apply(engine.strokeBegan(at: now))
        if engine.tool == .eraser { updateEraserPreview(with: live) }
        notify(.ink)
        return true
    }

    func continueStroke(_ point: InkPoint) {
        guard engine.penDown else { return }
        let t = Int(clock() - liveStartedAt)
        if let last = live.last, last.x == point.x, last.y == point.y { return }
        let sample = InkPoint(x: point.x, y: point.y, t: max(t, live.last?.t ?? 0))
        live.append(sample)
        if engine.tool == .eraser {
            // Test the newest segment only. Earlier samples are in the set already.
            updateEraserPreview(with: Array(live.suffix(2)))
        }
        notify(.ink)
    }

    func endStroke(_ point: InkPoint? = nil) {
        guard engine.penDown else { return }
        if let point { continueStroke(point) }
        let points = live
        live = []
        erasing = []
        apply(engine.strokeEnded(points: points, at: clock()))
        notify(.ink)
    }

    private func cancelLiveStroke() {
        guard engine.penDown else { return }
        // Ends the stroke with no samples, so the engine leaves no mark.
        live = []
        erasing = []
        apply(engine.strokeEnded(points: [], at: clock()))
        notify(.ink)
    }

    private func updateEraserPreview(with path: [InkPoint]) {
        let hit = engine.document.strokesHit(by: path, radius: engine.config.eraserRadius,
                                             aspect: engine.config.aspect)
        erasing.formUnion(hit)
    }

    /// The pen and the ink live on one display. Moving to another display
    /// clears the ink there first, so that its moment closes with its frame.
    private func moveInk(to newDisplay: CGDirectDisplayID) {
        guard newDisplay != display else { return }
        if !engine.document.isEmpty { apply(engine.clearAll(at: clock())) }
        display = newDisplay
        notify(.display)
    }

    // MARK: Effects and time

    /// Runs the timers that are due. The expiry timer calls it, and so do tests.
    func tick() { apply(engine.tick(at: clock())) }

    /// Closes the open moment. Call before the session ends.
    func finish() { apply(engine.finish()) }

    private func apply(_ effects: [AnnotationEngine.Effect]) {
        for effect in effects {
            effectCount += 1
            switch effect {
            case .inkChanged:
                notify(.ink)
            case .inkExpired:
                notify(.expired)
            case .captureFrame(let token):
                session.captureFrame(token: token, mode: engine.mode)
            case .momentClosed(let draft):
                session.commit(draft)
            case .penChanged(let on):
                notify(.pen)
                // Whiteboard and playground end with the pen, for example at expiry.
                if !on, engine.mode != .screen {
                    apply(engine.setMode(.screen, at: clock()))
                }
            case .modeChanged:
                notify(.mode)
            }
        }
        reschedule()
    }

    private func reschedule() {
        timer?.invalidate()
        timer = nil
        guard let wake = engine.nextWakeMs else { return }
        let delay = max(0, Double(wake - clock()) / 1000)
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.01
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Frames

    /// The ink as it is now, for a frame of `size` points.
    func snapshot(size: CGSize, scale: CGFloat) -> InkSnapshot {
        InkSnapshot(strokes: strokes.map(\.points), size: size, scale: scale,
                    backdrop: .forMode(engine.mode), style: style)
    }
}
