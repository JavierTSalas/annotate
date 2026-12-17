import AnnotateCore
import AppKit
import QuartzCore

/// The radial wheel of the hotkey hold.
///
/// A borderless panel that never takes focus or clicks. It is built once at
/// launch and kept ordered out, so showing it costs one frame. It follows the
/// selection of `HotkeyGesture`; it decides nothing itself.
@MainActor
final class WheelWindow: NSPanel {
    let wheel: WheelView
    let wheelLayout: WheelLayout

    /// Space around the disc for its shadow.
    private static let margin: CGFloat = 12

    init(layout: WheelLayout = Theme.wheelLayout) {
        self.wheelLayout = layout
        let side = CGFloat(2 * layout.radius) + 2 * Self.margin
        let rect = NSRect(x: 0, y: 0, width: side, height: side)
        wheel = WheelView(frame: rect, layout: layout)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = Levels.wheel
        collectionBehavior = Levels.everywhere
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
        isMovable = false
        title = "Annotate wheel"
        contentView = wheel
        // Warm the backing store and the layer tree once, invisibly.
        alphaValue = 0
        orderFrontRegardless()
        displayIfNeeded()
        orderOut(nil)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The window number, for tests and the CLI.
    var number: Int { windowNumber }

    /// The item the wheel shows as selected.
    var highlighted: WheelItem? { wheel.highlighted }

    /// Opens the wheel centered at a point in screen coordinates (y up). The
    /// wheel stays inside the visible frame of the screen under the point.
    func show(at center: NSPoint) {
        let screen = NSScreen.screens.first { NSMouseInRect(center, $0.frame, false) } ?? NSScreen.main
        let size = frame.size
        var origin = NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
        if let visible = screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        }
        // Icons render again only when the pixel density changes.
        if let screen, screen.backingScaleFactor != wheel.scale { wheel.setScale(screen.backingScaleFactor) }
        wheel.highlight(nil, animated: false)
        setFrameOrigin(origin)
        alphaValue = 1
        orderFrontRegardless()
        wheel.popIn()
    }

    func highlight(_ item: WheelItem?) {
        wheel.highlight(item, animated: true)
    }

    /// Closes at once. A selection should feel instant.
    func hide() {
        guard isVisible else { return }
        alphaValue = 0
        orderOut(nil)
        wheel.highlight(nil, animated: false)
    }
}

/// The drawing of the wheel: five ring segments on a dark disc, an icon and
/// a label per segment, and a hub with the selection.
///
/// Layers only, no `draw(_:)`. Angles follow `WheelLayout`: degrees
/// counterclockwise from +x with y up, so the view is not flipped.
@MainActor
final class WheelView: NSView {
    let wheelLayout: WheelLayout
    private(set) var highlighted: WheelItem?

    /// The disc and everything on it. Scales about its center for the pop-in.
    private let disc = CALayer()
    private let backdrop = CAShapeLayer()
    private let hub = CAShapeLayer()
    private let hubText = CATextLayer()
    private var segments: [WheelItem: CAShapeLayer] = [:]
    private var icons: [WheelItem: CALayer] = [:]
    private var labels: [WheelItem: CATextLayer] = [:]
    /// The pixel density of the text and icons.
    private(set) var scale: CGFloat = 2

    // Geometry, in points.
    private var outerRadius: CGFloat { CGFloat(wheelLayout.radius) }
    private var ringInner: CGFloat { CGFloat(wheelLayout.deadZone) + 5 }
    private var ringOuter: CGFloat { outerRadius - 5 }
    /// The empty angle between two segments, in degrees.
    private static let gapDegrees: CGFloat = 1.6

    private static let symbols: [WheelItem: String] = [
        .pencil: "pencil.tip",
        .redo: "arrow.uturn.forward",
        .clearAll: "trash",
        .eraser: "eraser",
        .undo: "arrow.uturn.backward",
    ]

    private static let labelFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
    private static let hubFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
    private static let crossFont = NSFont.systemFont(ofSize: 16, weight: .medium)

    init(frame: NSRect, layout: WheelLayout) {
        self.wheelLayout = layout
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { false }
    override var isOpaque: Bool { false }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let factor = window?.backingScaleFactor, factor != scale { setScale(factor) }
    }

    // MARK: Build

    private var middle: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

    private func build() {
        guard let root = layer else { return }
        disc.bounds = bounds
        disc.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        disc.position = middle
        root.addSublayer(disc)

        let circle = CGPath(ellipseIn: circleRect(outerRadius), transform: nil)
        backdrop.path = circle
        backdrop.fillColor = Theme.ink900.withAlphaComponent(0.88).cg
        backdrop.strokeColor = NSColor.white.withAlphaComponent(0.12).cg
        backdrop.lineWidth = 1
        backdrop.shadowPath = circle
        backdrop.shadowColor = NSColor.black.cg
        backdrop.shadowOpacity = 0.32
        backdrop.shadowRadius = 8
        backdrop.shadowOffset = CGSize(width: 0, height: -2)
        disc.addSublayer(backdrop)

        for item in WheelLayout.items {
            let segment = CAShapeLayer()
            segment.path = segmentPath(for: item)
            segment.fillColor = Self.restFill
            disc.addSublayer(segment)
            segments[item] = segment

            let (iconCenter, labelCenter) = anchors(for: item)
            let icon = CALayer()
            icon.position = iconCenter
            icon.opacity = Self.restIconOpacity
            disc.addSublayer(icon)
            icons[item] = icon

            let label = textLayer(item.title, font: Self.labelFont)
            label.bounds = CGRect(x: 0, y: 0, width: 72, height: lineHeight(Self.labelFont))
            label.position = labelCenter
            label.foregroundColor = Self.restText
            disc.addSublayer(label)
            labels[item] = label
        }

        hub.path = CGPath(ellipseIn: circleRect(CGFloat(wheelLayout.deadZone)), transform: nil)
        hub.fillColor = NSColor.white.withAlphaComponent(0.06).cg
        hub.strokeColor = NSColor.white.withAlphaComponent(0.10).cg
        hub.lineWidth = 1
        disc.addSublayer(hub)

        hubText.alignmentMode = .center
        hubText.truncationMode = .end
        hubText.position = middle
        disc.addSublayer(hubText)
        setHubText(nil)
        setScale(scale)
    }

    /// Sets the pixel density for text and icons.
    func setScale(_ factor: CGFloat) {
        scale = factor
        for (item, icon) in icons {
            guard let name = Self.symbols[item], let image = Self.symbol(name) else { continue }
            icon.bounds = CGRect(origin: .zero, size: image.size)
            icon.contentsScale = image.recommendedLayerContentsScale(factor)
            icon.contents = image.layerContents(forContentsScale: icon.contentsScale)
        }
        for label in labels.values { label.contentsScale = factor }
        hubText.contentsScale = factor
    }

    // MARK: State

    func highlight(_ item: WheelItem?, animated: Bool) {
        guard item != highlighted else { return }
        let previous = highlighted
        highlighted = item
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.07)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        if let previous {
            segments[previous]?.fillColor = Self.restFill
            labels[previous]?.foregroundColor = Self.restText
            icons[previous]?.opacity = Self.restIconOpacity
        }
        if let item {
            segments[item]?.fillColor = Theme.coral.cg
            labels[item]?.foregroundColor = NSColor.white.cg
            icons[item]?.opacity = 1
        }
        CATransaction.commit()
        // The hub text changes at once. A fading word reads as lag.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setHubText(item)
        CATransaction.commit()
    }

    /// Scales the disc from 0.86 to 1 and fades it in.
    func popIn() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        disc.removeAllAnimations()
        disc.opacity = 1
        disc.transform = CATransform3DIdentity
        CATransaction.commit()

        let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.0)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.86
        grow.toValue = 1.0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.duration = Theme.wheelDuration
        group.timingFunction = timing
        disc.add(group, forKey: "popIn")
    }

    // MARK: Drawing helpers

    private static var restFill: CGColor { NSColor.white.withAlphaComponent(0.05).cg }
    private static var restText: CGColor { NSColor.white.withAlphaComponent(0.72).cg }
    private static let restIconOpacity: Float = 0.92

    private func circleRect(_ radius: CGFloat) -> CGRect {
        CGRect(x: middle.x - radius, y: middle.y - radius, width: 2 * radius, height: 2 * radius)
    }

    /// An annular sector around the segment angle. Counterclockwise is the
    /// direction of growing angle, with y up.
    private func segmentPath(for item: WheelItem) -> CGPath {
        let mid = CGFloat(WheelLayout.centerAngle(of: item)) * .pi / 180
        let half = (CGFloat(WheelLayout.segmentDegrees) / 2 - Self.gapDegrees / 2) * .pi / 180
        let path = CGMutablePath()
        path.addArc(center: middle, radius: ringOuter, startAngle: mid - half, endAngle: mid + half, clockwise: false)
        path.addArc(center: middle, radius: ringInner, startAngle: mid + half, endAngle: mid - half, clockwise: true)
        path.closeSubpath()
        return path
    }

    /// The icon and label centers of a segment: the icon just outside the
    /// middle of the ring, the label under it.
    private func anchors(for item: WheelItem) -> (icon: CGPoint, label: CGPoint) {
        let angle = CGFloat(WheelLayout.centerAngle(of: item)) * .pi / 180
        let r = (ringInner + ringOuter) / 2
        let c = CGPoint(x: middle.x + r * cos(angle), y: middle.y + r * sin(angle))
        return (CGPoint(x: c.x, y: c.y + 6), CGPoint(x: c.x, y: c.y - 13))
    }

    private func setHubText(_ item: WheelItem?) {
        let font = item == nil ? Self.crossFont : Self.hubFont
        hubText.string = item?.title ?? "×"
        hubText.font = font
        hubText.fontSize = font.pointSize
        hubText.foregroundColor = NSColor.white.withAlphaComponent(item == nil ? 0.55 : 1).cg
        let width = CGFloat(wheelLayout.deadZone) * 2 - 6
        hubText.bounds = CGRect(x: 0, y: 0, width: width, height: lineHeight(font))
        hubText.position = middle
    }

    private func textLayer(_ string: String, font: NSFont) -> CATextLayer {
        let text = CATextLayer()
        text.string = string
        text.font = font
        text.fontSize = font.pointSize
        text.alignmentMode = .center
        text.truncationMode = .end
        text.contentsScale = scale
        return text
    }

    private func lineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender)
    }

    private static func symbol(_ name: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
    }
}
