import Foundation

/// A segment of the wheel.
public enum WheelItem: String, Codable, Sendable, CaseIterable {
    case pencil
    case redo
    case clearAll = "clear_all"
    case eraser
    case undo

    public var title: String {
        switch self {
        case .pencil: return "Pencil"
        case .eraser: return "Eraser"
        case .undo: return "Undo"
        case .redo: return "Redo"
        case .clearAll: return "Clear all"
        }
    }

    /// True for the items that choose a tool. The others act once.
    public var isTool: Bool { self == .pencil || self == .eraser }
}

/// The geometry of the wheel. Five equal segments, Pencil at the top, then
/// clockwise Redo, Clear all, Eraser, Undo. Undo sits left and Redo right.
///
/// Coordinates are points with y up (AppKit), relative to the wheel center.
public struct WheelLayout: Sendable, Equatable {
    /// Inside this radius the pointer selects nothing: release cancels.
    public var deadZone: Double
    /// Outer radius of the drawn wheel.
    public var radius: Double

    public init(deadZone: Double = 26, radius: Double = 104) {
        self.deadZone = deadZone
        self.radius = radius
    }

    public static let items: [WheelItem] = [.pencil, .redo, .clearAll, .eraser, .undo]
    public static var segmentDegrees: Double { 360 / Double(items.count) }

    /// The angle of the segment center, in degrees, counterclockwise from +x.
    public static func centerAngle(of item: WheelItem) -> Double {
        let i = Double(items.firstIndex(of: item)!)
        return normalize(90 - i * segmentDegrees)
    }

    /// The item under an offset from the center, or nil in the dead zone.
    public func item(at dx: Double, _ dy: Double) -> WheelItem? {
        guard (dx * dx + dy * dy).squareRoot() >= deadZone else { return nil }
        let angle = Self.normalize(atan2(dy, dx) * 180 / .pi)
        // Distance clockwise from the top, shifted by half a segment.
        let fromTop = Self.normalize(90 - angle + Self.segmentDegrees / 2)
        let index = Int(fromTop / Self.segmentDegrees) % Self.items.count
        return Self.items[index]
    }

    static func normalize(_ degrees: Double) -> Double {
        let d = degrees.truncatingRemainder(dividingBy: 360)
        return d < 0 ? d + 360 : d
    }
}

/// The rules of the hotkey, as a pure state machine.
///
/// - Key-down arms the pen at once, so a tap costs no wait.
/// - Tap while the pen is live: the pen switches off at key-up.
/// - Hold for `holdMs`: the wheel opens at the pointer. Release over a
///   segment selects it. Release in the center closes the wheel and keeps
///   the pen live, so a slow tap still works.
/// - Flick: a fast move past `flickDistance` before the wheel opens selects
///   that segment at once. The wheel never draws. Only while the pen was
///   already live at key-down: a key-down that switches the pen on is often
///   followed by a move to where the person wants to write. That move ends
///   the gesture with the pen on, and never undoes, redoes or clears.
/// - A tool item (Pencil, Eraser) leaves the pen live. An action item (Undo,
///   Redo, Clear all) restores the pen state from before the key-down. Clear
///   all on the screen also switches the pen off: that rule is in
///   `AnnotationEngine.clearAllAndRelease`.
/// - Esc while the key is down closes the wheel and switches the pen off.
///
/// The caller passes monotonic milliseconds and pointer positions in points
/// with y up. It calls `tick` at `nextWakeMs` while the key is down.
public struct HotkeyGesture: Sendable, Equatable {
    public struct Config: Sendable, Equatable {
        public var holdMs: Int64
        public var flickDistance: Double
        public var layout: WheelLayout

        public init(holdMs: Int64 = 180, flickDistance: Double = 30, layout: WheelLayout = .init()) {
            self.holdMs = holdMs
            self.flickDistance = flickDistance
            self.layout = layout
        }
    }

    public enum Action: Sendable, Equatable {
        case penOn
        case penOff
        /// Open the wheel centered at this point.
        case showWheel(x: Double, y: Double)
        /// The segment under the pointer changed. Nil is the center.
        case highlight(WheelItem?)
        case hideWheel
        case select(WheelItem)
        /// The hold ended with no selection.
        case cancel
    }

    private enum State: Sendable, Equatable {
        case idle
        case pressed(downAt: Int64, penWasOn: Bool, x: Double, y: Double, wheel: Bool, highlighted: WheelItem?)
        /// A flick selected. Wait for key-up and ignore it.
        case consumed
    }

    public var config: Config
    private var state: State = .idle

    public init(config: Config = .init()) {
        self.config = config
    }

    public var isKeyDown: Bool { state != .idle }
    public var isWheelOpen: Bool {
        if case .pressed(_, _, _, _, true, _) = state { return true }
        return false
    }

    /// When `tick` has work: the hold threshold of a pressed key.
    public var nextWakeMs: Int64? {
        if case .pressed(let down, _, _, _, false, _) = state { return down + config.holdMs }
        return nil
    }

    /// Key-down. Auto-repeat key-downs while the key is held are ignored.
    public mutating func keyDown(at now: Int64, penOn: Bool, x: Double, y: Double) -> [Action] {
        guard state == .idle else { return [] }
        state = .pressed(downAt: now, penWasOn: penOn, x: x, y: y, wheel: false, highlighted: nil)
        return penOn ? [] : [.penOn]
    }

    public mutating func tick(at now: Int64) -> [Action] {
        guard case .pressed(let down, let was, let x, let y, false, _) = state, now - down >= config.holdMs else {
            return []
        }
        state = .pressed(downAt: down, penWasOn: was, x: x, y: y, wheel: true, highlighted: nil)
        return [.showWheel(x: x, y: y)]
    }

    public mutating func pointer(at now: Int64, x px: Double, y py: Double) -> [Action] {
        guard case .pressed(let down, let was, let x, let y, let wheel, let highlighted) = state else { return [] }
        let (dx, dy) = (px - x, py - y)
        if !wheel {
            // The hold threshold may have passed between two events.
            if now - down >= config.holdMs {
                var actions = tick(at: now)
                actions += pointer(at: now, x: px, y: py)
                return actions
            }
            guard (dx * dx + dy * dy).squareRoot() >= config.flickDistance else { return [] }
            // The pen was off: this is a move to where the person writes. The pen stays
            // on, and neither a flick nor a wheel that opens late selects anything.
            guard was else {
                state = .consumed
                return []
            }
            guard let item = config.layout.item(at: dx, dy) else { return [] }
            state = .consumed
            return finish(item, penWasOn: was)
        }
        let item = config.layout.item(at: dx, dy)
        guard item != highlighted else { return [] }
        state = .pressed(downAt: down, penWasOn: was, x: x, y: y, wheel: true, highlighted: item)
        return [.highlight(item)]
    }

    public mutating func keyUp(at now: Int64, x px: Double, y py: Double) -> [Action] {
        switch state {
        case .idle:
            return []
        case .consumed:
            state = .idle
            return []
        case .pressed(let down, let was, let x, let y, let wheel, _):
            state = .idle
            if wheel || now - down >= config.holdMs {
                let item = config.layout.item(at: px - x, py - y)
                let hide: [Action] = wheel ? [.hideWheel] : []
                // The center cancels the wheel only. The pen keeps the state of
                // the key-down, so a slow tap still switches the pen on.
                guard let item else { return hide + [.cancel] }
                return hide + finish(item, penWasOn: was)
            }
            // A tap. Key-down already switched the pen on when it was off.
            return was ? [.penOff] : []
        }
    }

    /// Esc while the key is down closes the wheel and switches the pen off.
    public mutating func escape() -> [Action] {
        guard case .pressed(_, _, _, _, let wheel, _) = state else { return [] }
        state = .consumed
        return (wheel ? [.hideWheel] : []) + [.cancel, .penOff]
    }

    private func finish(_ item: WheelItem, penWasOn: Bool) -> [Action] {
        if item.isTool { return [.select(item)] }
        return [.select(item)] + (penWasOn ? [] : [.penOff])
    }
}
