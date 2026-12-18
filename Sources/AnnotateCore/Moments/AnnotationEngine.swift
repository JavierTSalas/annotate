import Foundation

/// A burst of strokes that closed. The store turns it into a saved moment.
public struct MomentDraft: Sendable, Equatable {
    /// Monotonic time of the first pen-down of the burst, in milliseconds.
    public var startedAtMs: Int64
    /// Monotonic time of the last pen-up of the burst, in milliseconds.
    public var endedAtMs: Int64
    /// The frame to keep: the one requested at the last pen-up.
    public var frameToken: Int
    public var mode: CanvasMode
    /// The strokes of this burst that are still on screen.
    public var strokes: [Stroke]
}

/// The rules of Annotate as a pure state machine.
///
/// The engine owns the ink, the pen state, the expiry timer and the moment
/// grouping. It has no clock and no I/O: the caller passes monotonic time in
/// milliseconds and acts on the returned effects. This keeps the rules
/// testable on any platform.
///
/// Rules:
/// - **Expiry.** One timer covers all ink. Each pen-up, erase, undo, redo or
///   clear restarts it. The timer does not run while the pen is down. When it
///   fires, the ink clears (undoable) and the pen switches off.
/// - **Moments.** A burst opens at the first pen-down. Each pen-up asks for a
///   frame. The burst closes after `momentGapMs` without a stroke, or at a
///   clear, an expiry, a pen-off or a mode change. The moment keeps the last
///   frame of the burst.
/// - **Playground** saves nothing: no frames and no moments.
public struct AnnotationEngine: Sendable {
    public struct Config: Sendable, Equatable, Codable {
        /// Time from the last activity to the fade. 0 means never.
        public var expiryMs: Int64
        /// Pause that closes a burst of strokes.
        public var momentGapMs: Int64
        /// Eraser radius as a fraction of display height.
        public var eraserRadius: Double
        /// Display width divided by height.
        public var aspect: Double

        public init(expiryMs: Int64 = 60_000, momentGapMs: Int64 = 2_500,
                    eraserRadius: Double = 0.015, aspect: Double = 1.6) {
            self.expiryMs = expiryMs
            self.momentGapMs = momentGapMs
            self.eraserRadius = eraserRadius
            self.aspect = aspect
        }
    }

    public enum Effect: Sendable, Equatable {
        /// The ink on screen changed. Redraw.
        case inkChanged
        /// Take a frame of the screen now and keep it under this token.
        case captureFrame(token: Int)
        /// A burst closed. Save it with the frame of `frameToken`.
        case momentClosed(MomentDraft)
        /// The timer fired. Fade the ink out.
        case inkExpired
        /// The pen switched on or off.
        case penChanged(Bool)
        /// The canvas mode changed.
        case modeChanged(CanvasMode)
    }

    private struct Burst: Sendable {
        var startedAtMs: Int64
        var lastPenUpMs: Int64?
        var frameToken: Int?
        var strokeIDs: Set<Int> = []
        var mode: CanvasMode
    }

    public var config: Config
    public private(set) var document = InkDocument()
    public private(set) var penArmed = false
    public private(set) var penDown = false
    public private(set) var mode: CanvasMode = .screen
    public private(set) var tool: Tool = .pencil

    private var lastActivityMs: Int64?
    private var burst: Burst?
    private var nextToken = 1

    public init(config: Config = Config()) {
        self.config = config
    }

    // MARK: Inputs

    public mutating func setPen(armed: Bool, at now: Int64) -> [Effect] {
        guard armed != penArmed else { return [] }
        var effects: [Effect] = []
        if !armed {
            penDown = false
            effects += closeBurst()
        }
        penArmed = armed
        lastActivityMs = now
        effects.append(.penChanged(armed))
        return effects
    }

    public mutating func setTool(_ newTool: Tool) {
        tool = newTool
    }

    public mutating func setMode(_ newMode: CanvasMode, at now: Int64) -> [Effect] {
        guard newMode != mode else { return [] }
        var effects = closeBurst()
        // Ink does not carry over between canvases.
        if document.clear(.user) { effects.append(.inkChanged) }
        // The new document has no history. Its ids continue, because the
        // canvas caches the path of a stroke by its id.
        document = InkDocument(continuingIDsOf: document)
        mode = newMode
        lastActivityMs = now
        effects.append(.modeChanged(newMode))
        return effects
    }

    /// Pen-down. Ignored when the pen is off.
    public mutating func strokeBegan(at now: Int64) -> [Effect] {
        guard penArmed, !penDown else { return [] }
        penDown = true
        if tool == .pencil, burst == nil, mode != .playground {
            burst = Burst(startedAtMs: now, mode: mode)
        }
        return []
    }

    /// Pen-up with the samples of the stroke.
    public mutating func strokeEnded(points: [InkPoint], at now: Int64) -> [Effect] {
        guard penArmed, penDown else { return [] }
        penDown = false
        lastActivityMs = now
        var changed = false
        switch tool {
        case .pencil:
            guard !points.isEmpty else { break }
            let stroke = document.add(points: points)
            burst?.strokeIDs.insert(stroke.id)
            changed = true
        case .eraser:
            let hit = document.strokesHit(by: points, radius: config.eraserRadius, aspect: config.aspect)
            changed = document.erase(ids: hit)
        }
        guard changed else {
            // A pen-down that left no mark must not hold a burst open.
            if burst?.frameToken == nil { burst = nil }
            return []
        }
        return [.inkChanged] + requestFrame(at: now)
    }

    public mutating func undo(at now: Int64) -> [Effect] {
        guard !penDown, document.undo() else { return [] }
        lastActivityMs = now
        return [.inkChanged] + requestFrame(at: now)
    }

    public mutating func redo(at now: Int64) -> [Effect] {
        guard !penDown, document.redo() else { return [] }
        lastActivityMs = now
        return [.inkChanged] + requestFrame(at: now)
    }

    /// Clears the ink. The pen stays as it is.
    public mutating func clearAll(at now: Int64) -> [Effect] {
        penDown = false
        var effects = closeBurst()
        if document.clear(.user) { effects.append(.inkChanged) }
        lastActivityMs = now
        return effects
    }

    /// Clear all as the person asks for it: the bar, the wheel, `annotate clear`. On the
    /// screen it also switches the pen off: the person is done with this ink, and the mouse
    /// reaches the windows again without a second step. A whiteboard and a playground exist
    /// only while the pen is live, so there the pen stays on.
    public mutating func clearAllAndRelease(at now: Int64) -> [Effect] {
        var effects = clearAll(at: now)
        if mode == .screen { effects += setPen(armed: false, at: now) }
        return effects
    }

    /// Advances time. Call at `nextWakeMs`, or on every display frame.
    public mutating func tick(at now: Int64) -> [Effect] {
        guard !penDown else { return [] }
        var effects: [Effect] = []
        if let b = burst, let up = b.lastPenUpMs, now - up >= config.momentGapMs {
            effects += closeBurst()
        }
        if config.expiryMs > 0, let last = lastActivityMs, now - last >= config.expiryMs,
           penArmed || !document.isEmpty {
            effects += closeBurst()
            if document.clear(.expiry) { effects.append(.inkExpired) }
            if penArmed {
                penArmed = false
                effects.append(.penChanged(false))
            }
            lastActivityMs = nil
        }
        return effects
    }

    /// Closes an open burst. Call when the session ends.
    public mutating func finish() -> [Effect] {
        penDown = false
        return closeBurst()
    }

    /// The next monotonic time at which `tick` has work, if any.
    public var nextWakeMs: Int64? {
        guard !penDown else { return nil }
        var wake: Int64?
        if let up = burst?.lastPenUpMs { wake = up + config.momentGapMs }
        if config.expiryMs > 0, let last = lastActivityMs, penArmed || !document.isEmpty {
            wake = min(wake ?? .max, last + config.expiryMs)
        }
        return wake
    }

    /// The monotonic time at which the ink fades and the pen switches off,
    /// if a fade is due. Nil while the pen is down.
    public var expiresAtMs: Int64? {
        guard !penDown, config.expiryMs > 0, let last = lastActivityMs, penArmed || !document.isEmpty else {
            return nil
        }
        return last + config.expiryMs
    }

    // MARK: Internals

    /// Asks for a frame when a burst is open. The last frame wins.
    private mutating func requestFrame(at now: Int64) -> [Effect] {
        guard burst != nil else { return [] }
        let token = nextToken
        nextToken += 1
        burst?.frameToken = token
        burst?.lastPenUpMs = now
        return [.captureFrame(token: token)]
    }

    private mutating func closeBurst() -> [Effect] {
        guard let b = burst else { return [] }
        burst = nil
        guard let token = b.frameToken, let ended = b.lastPenUpMs else { return [] }
        let kept = document.strokes.filter { b.strokeIDs.contains($0.id) }
        guard !kept.isEmpty else { return [] }
        return [.momentClosed(MomentDraft(startedAtMs: b.startedAtMs, endedAtMs: ended,
                                          frameToken: token, mode: b.mode, strokes: kept))]
    }
}
