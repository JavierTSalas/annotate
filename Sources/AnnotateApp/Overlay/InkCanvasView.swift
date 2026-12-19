import AnnotateCore
import AppKit
import QuartzCore

/// The ink of one display, drawn with Core Animation shape layers.
///
/// Layers, bottom to top: backdrop (whiteboard or playground), halos, ink,
/// live stroke, edge glow. The halos sit under all ink, so that a halo never
/// covers a stroke. No SwiftUI is in the stroke path.
///
/// The view is not flipped, so its layers have the origin at the bottom left
/// on screen and offscreen alike. Paths are built with `yUp`.
@MainActor
final class InkCanvasView: NSView {
    let displayID: CGDirectDisplayID
    weak var controller: InkController?

    private let backdrop = CALayer()
    private let inkGroup = CALayer()
    private let committedHalo = CAShapeLayer()
    private let committedInk = CAShapeLayer()
    private let dimmedHalo = CAShapeLayer()
    private let dimmedInk = CAShapeLayer()
    private let liveHalo = CAShapeLayer()
    private let liveInk = CAShapeLayer()
    private let glow = CAShapeLayer()

    /// Paths of committed strokes by id, for the current size. Each entry
    /// keeps a fingerprint of its points, so a reused id never shows an old
    /// shape. Ids that are no longer alive are dropped on every render.
    private struct CachedPath {
        let path: CGPath
        let count: Int
        let first: InkPoint?
        let last: InkPoint?

        func matches(_ points: [InkPoint]) -> Bool {
            count == points.count && first == points.first && last == points.last
        }
    }

    private var pathCache: [Int: CachedPath] = [:]
    /// The number of cached stroke paths, read by tests.
    var cachedPathCount: Int { pathCache.count }
    private var cacheSize: CGSize = .zero
    private var tracking: NSTrackingArea?
    private(set) var renderCount = 0
    /// The style that the layers have now. `render` brings it in step with the controller.
    private(set) var style = InkStyle.standard

    init(frame: NSRect, displayID: CGDirectDisplayID) {
        self.displayID = displayID
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        guard let root = layer else { return }
        root.actions = Self.noActions
        backdrop.actions = Self.noActions
        backdrop.opacity = 0
        root.addSublayer(backdrop)
        inkGroup.actions = Self.noActions
        root.addSublayer(inkGroup)
        for (shape, color, dimmed) in [(committedHalo, Theme.halo, false), (dimmedHalo, Theme.halo, true),
                                       (liveHalo, Theme.halo, false), (committedInk, Theme.coral, false),
                                       (dimmedInk, Theme.coral, true), (liveInk, Theme.coral, false)] {
            Self.styleStroke(shape, color: color.cg)
            if dimmed { shape.opacity = 0.22 }
            inkGroup.addSublayer(shape)
        }
        glow.actions = Self.noActions
        glow.fillColor = nil
        glow.strokeColor = Theme.coral.cg
        glow.shadowColor = Theme.coral.cg
        glow.shadowOpacity = 0.9
        glow.shadowRadius = Theme.glowBlur
        glow.shadowOffset = .zero
        glow.opacity = 0
        root.addSublayer(glow)
        layoutLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    static let noActions: [String: any CAAction] = [
        "path": NSNull(), "opacity": NSNull(), "bounds": NSNull(), "position": NSNull(),
        "contents": NSNull(), "backgroundColor": NSNull(), "lineWidth": NSNull(), "sublayers": NSNull(),
        "hidden": NSNull(), "frame": NSNull(), "shadowPath": NSNull(),
    ]

    private static func styleStroke(_ shape: CAShapeLayer, color: CGColor) {
        shape.actions = noActions
        shape.fillColor = nil
        shape.strokeColor = color
        shape.lineCap = .round
        shape.lineJoin = .round
    }

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        layoutLayers()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutLayers()
        render()
    }

    private func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        backdrop.frame = b
        inkGroup.frame = b
        for case let shape as CAShapeLayer in inkGroup.sublayers ?? [] { shape.frame = b }
        glow.frame = b
        let ring = CGPath(rect: b.insetBy(dx: Theme.glowWidth / 2, dy: Theme.glowWidth / 2), transform: nil)
        glow.path = ring
        glow.lineWidth = Theme.glowWidth
        glow.shadowPath = ring.copy(strokingWithWidth: Theme.glowWidth, lineCap: .butt, lineJoin: .miter,
                                    miterLimit: 10)
        for shape in [committedHalo, dimmedHalo, liveHalo] { shape.lineWidth = style.haloWidth(displayHeight: b.height) }
        for shape in [committedInk, dimmedInk, liveInk] { shape.lineWidth = style.inkWidth(displayHeight: b.height) }
        CATransaction.commit()
    }

    /// Draws all ink in a new color and width: what is on screen and what comes after.
    func apply(_ new: InkStyle) {
        guard new != style else { return }
        style = new
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let height = bounds.height
        for shape in [committedHalo, dimmedHalo, liveHalo] { shape.lineWidth = new.haloWidth(displayHeight: height) }
        for shape in [committedInk, dimmedInk, liveInk] {
            shape.lineWidth = new.inkWidth(displayHeight: height)
            shape.strokeColor = new.cg
        }
        CATransaction.commit()
    }

    // MARK: Rendering

    /// True when this display holds the ink.
    private var holdsInk: Bool { controller?.display == displayID }

    /// Redraws the strokes. Cost: one path append per stroke from the cache,
    /// plus the live stroke.
    func render() {
        renderCount += 1
        if let now = controller?.style { apply(now) }
        let size = bounds.size
        if size != cacheSize {
            pathCache.removeAll()
            cacheSize = size
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let controller, holdsInk, size.width > 0 else {
            for shape in [committedHalo, committedInk, dimmedHalo, dimmedInk, liveHalo, liveInk] { shape.path = nil }
            pathCache.removeAll()
            return
        }
        let strokes = controller.strokes
        let erasing = controller.erasing
        let kept = CGMutablePath(), dimmed = CGMutablePath()
        var alive = Set<Int>()
        for stroke in strokes {
            alive.insert(stroke.id)
            let path: CGPath
            if let cached = pathCache[stroke.id], cached.matches(stroke.points) {
                path = cached.path
            } else {
                path = InkPath.make(stroke.points, in: size, yUp: true)
                pathCache[stroke.id] = CachedPath(path: path, count: stroke.points.count,
                                                  first: stroke.points.first, last: stroke.points.last)
            }
            (erasing.contains(stroke.id) ? dimmed : kept).addPath(path)
        }
        if pathCache.count != alive.count {
            pathCache = pathCache.filter { alive.contains($0.key) }
        }
        committedHalo.path = kept
        committedInk.path = kept
        dimmedHalo.path = erasing.isEmpty ? nil : dimmed
        dimmedInk.path = erasing.isEmpty ? nil : dimmed
        if controller.isDrawing, controller.tool == .pencil, !controller.live.isEmpty {
            let live = InkPath.make(controller.live, in: size, yUp: true)
            liveHalo.path = live
            liveInk.path = live
        } else {
            liveHalo.path = nil
            liveInk.path = nil
        }
    }

    /// Fades out what the canvas shows now, then removes it. The model is
    /// already empty, so the next render draws nothing under the fade.
    func fadeOutCurrentInk(duration: TimeInterval) {
        guard let root = layer, committedInk.path != nil, !(committedInk.path?.isEmpty ?? true) else { return }
        let ghost = CALayer()
        ghost.frame = bounds
        ghost.actions = Self.noActions
        for source in [committedHalo, committedInk] {
            let copy = CAShapeLayer()
            Self.styleStroke(copy, color: source.strokeColor ?? Theme.coral.cg)
            copy.frame = bounds
            copy.lineWidth = source.lineWidth
            copy.path = source.path
            ghost.addSublayer(copy)
        }
        root.insertSublayer(ghost, above: inkGroup)
        CATransaction.begin()
        CATransaction.setCompletionBlock { ghost.removeFromSuperlayer() }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        ghost.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    /// The pen-live signal: a thin glow around the display edge.
    func setPenLive(_ live: Bool, animated: Bool = true) {
        let target: Float = live ? 1 : 0
        guard glow.opacity != target else { return }
        if animated {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = glow.presentation()?.opacity ?? glow.opacity
            a.toValue = target
            a.duration = Theme.glowDuration
            glow.add(a, forKey: "glow")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glow.opacity = target
        CATransaction.commit()
        if live { updateCursor() }
    }

    var isGlowing: Bool { glow.opacity > 0 }

    /// Whiteboard paper or the playground dim, on the display that holds the pen.
    func setBackdrop(_ mode: CanvasMode?) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(Theme.slideDuration)
        switch mode {
        case .whiteboard?:
            backdrop.backgroundColor = Theme.paper.cg
            backdrop.opacity = 1
        case .playground?:
            backdrop.backgroundColor = Theme.playgroundDim.cg
            backdrop.opacity = 1
        default:
            backdrop.opacity = 0
        }
        CATransaction.commit()
    }

    var backdropVisible: Bool { backdrop.opacity > 0 }

    // MARK: Input

    private func normalized(_ event: NSEvent) -> InkPoint {
        let p = convert(event.locationInWindow, from: nil)
        let w = max(bounds.width, 1), h = max(bounds.height, 1)
        // Window points have the origin at the bottom left. Samples use the top left.
        return InkPoint(x: min(max(p.x / w, 0), 1), y: min(max(1 - p.y / h, 0), 1))
    }

    override func mouseDown(with event: NSEvent) {
        guard let controller else { return }
        controller.beginStroke(normalized(event), display: displayID)
    }

    override func mouseDragged(with event: NSEvent) {
        controller?.continueStroke(normalized(event))
    }

    override func mouseUp(with event: NSEvent) {
        controller?.endStroke(normalized(event))
    }

    // MARK: Input from the pen tap

    /// A point in screen coordinates (AppKit, y up) as a sample of this display.
    private func normalized(screen point: NSPoint) -> InkPoint {
        let frame = window?.frame ?? NSRect(origin: .zero, size: bounds.size)
        let w = max(frame.width, 1), h = max(frame.height, 1)
        return InkPoint(x: min(max((point.x - frame.minX) / w, 0), 1), y: min(max(1 - (point.y - frame.minY) / h, 0), 1))
    }

    /// Pen-down that `PenTap` took before it reached the app below. Returns false when the pen is off.
    func beginTappedStroke(at point: NSPoint) -> Bool {
        guard let controller else { return false }
        return controller.beginStroke(normalized(screen: point), display: displayID)
    }

    func continueTappedStroke(at point: NSPoint) {
        controller?.continueStroke(normalized(screen: point))
    }

    /// Nil ends the stroke where it is, for example when the pen goes off mid-stroke.
    func endTappedStroke(at point: NSPoint?) {
        controller?.endStroke(point.map { normalized(screen: $0) })
    }

    // MARK: Cursor

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved,
                                                         .mouseEnteredAndExited, .cursorUpdate],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor() }
    override func mouseEntered(with event: NSEvent) { updateCursor() }
    override func mouseMoved(with event: NSEvent) { updateCursor() }

    func updateCursor() {
        guard let controller, controller.penOn else { return }
        let height = bounds.height
        PenCursor.cursor(tool: controller.tool, eraserDiameter: controller.engine.config.eraserRadius * 2 * height,
                         ink: controller.style).set()
    }
}
