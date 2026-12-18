import AnnotateCore
import AppKit
import QuartzCore

/// The floating bar: Pencil, Eraser | Undo, Redo, Clear all | Record.
///
/// It sits at the bottom left of the pen's display. It slides in when the pen
/// goes live and tucks into the left edge when the pen goes off, leaving a
/// sliver that slides it back in on hover. It never takes focus and stays out
/// of screen recordings.
@MainActor
final class FloatingBar {
    static let margin: CGFloat = 12
    static let sliver: CGFloat = 6
    static let tuckDelay: TimeInterval = 0.6
    static let cornerRadius: CGFloat = 16

    private let controller: InkController
    private let session: SessionHost
    private let hotkeyDisplay: String

    private let panel: BarPanel
    /// The window level, read by tests: the bar must sit above the overlay.
    var level: NSWindow.Level { panel.level }
    private let content: BarContentView
    private let pencil: BarButton
    private let eraser: BarButton
    private let undoButton: BarButton
    private let redoButton: BarButton
    private let clearButton: BarButton
    private let recordButton: BarButton
    private let recordDot = NSView()
    /// The tucked sliver turns into a red gradient while recording.
    private let recordEdge = RecordingEdgeView()
    private let timerLabel = NSTextField(labelWithString: "00:00")
    private let timerGroup: NSStackView

    /// The display the bar lives on.
    private var screen: NSScreen?
    /// The frame the bar is at or is moving to.
    private var targetFrame: NSRect?
    private var tuckTimer: Timer?
    private var clockTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    /// A start or stop is in flight.
    private var recordPending = false

    private(set) var isShown = false
    /// When the last slide started, from `CACurrentMediaTime`. The bench reads it.
    private(set) var lastSlideStartedAt: CFTimeInterval?
    /// Called before Clear all, so the overlay can fade the ink.
    var onClearAll: (() -> Void)?

    var number: Int { panel.windowNumber }

    init(controller: InkController, session: SessionHost, hotkeyDisplay: String) {
        self.controller = controller
        self.session = session
        self.hotkeyDisplay = hotkeyDisplay

        let hint = hotkeyDisplay.isEmpty ? "" : " (\(hotkeyDisplay))"
        pencil = BarButton(symbol: "pencil.tip", tip: "Pencil\(hint)")
        eraser = BarButton(symbol: "eraser", tip: "Eraser")
        undoButton = BarButton(symbol: "arrow.uturn.backward", tip: "Undo")
        redoButton = BarButton(symbol: "arrow.uturn.forward", tip: "Redo")
        clearButton = BarButton(symbol: "trash", tip: "Clear All")
        recordButton = BarButton(symbol: "record.circle", tip: "Start Recording")

        timerGroup = NSStackView(views: [recordDot, timerLabel])
        timerGroup.orientation = .horizontal
        timerGroup.spacing = 5
        timerGroup.alignment = .centerY
        timerGroup.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 6)
        timerGroup.isHidden = true

        content = BarContentView(frame: NSRect(x: 0, y: 0, width: 300, height: 46))
        panel = BarPanel(contentRect: content.frame, styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)

        buildPanel()
        wire()

        controller.observe { [weak self] change in self?.handle(change) }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }

        screen = NSScreen.underPointer
        isShown = controller.penOn
        refresh()
        layout()
        panel.orderFrontRegardless()
    }

    // MARK: Building

    private func buildPanel() {
        panel.level = Levels.bar
        panel.collectionBehavior = Levels.everywhere
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.sharingType = .none
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.title = "Annotate bar"

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMask(radius: Self.cornerRadius)
        effect.translatesAutoresizingMaskIntoConstraints = false

        // A hairline rim keeps the edge crisp on any wallpaper.
        let rim = PassThroughView()
        rim.wantsLayer = true
        rim.layer?.cornerRadius = Self.cornerRadius
        rim.layer?.borderWidth = 0.5
        rim.layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        rim.translatesAutoresizingMaskIntoConstraints = false

        recordDot.wantsLayer = true
        recordDot.layer?.cornerRadius = 3.5
        recordDot.layer?.backgroundColor = Theme.recordRed.cgColor
        recordDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            recordDot.widthAnchor.constraint(equalToConstant: 7),
            recordDot.heightAnchor.constraint(equalToConstant: 7),
        ])
        timerLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        timerLabel.textColor = .labelColor

        let stack = NSStackView(views: [
            pencil, eraser, Self.separator(),
            undoButton, redoButton, clearButton, Self.separator(),
            recordButton, timerGroup,
        ])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        for view in stack.arrangedSubviews where view is SeparatorView {
            stack.setCustomSpacing(6, after: view)
            if let i = stack.arrangedSubviews.firstIndex(of: view), i > 0 {
                stack.setCustomSpacing(6, after: stack.arrangedSubviews[i - 1])
            }
        }
        stack.setCustomSpacing(4, after: recordButton)
        stack.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(effect)
        effect.addSubview(stack)
        content.addSubview(rim)
        recordEdge.translatesAutoresizingMaskIntoConstraints = false
        recordEdge.alphaValue = 0
        content.addSubview(recordEdge)
        NSLayoutConstraint.activate([
            effect.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            effect.topAnchor.constraint(equalTo: content.topAnchor),
            effect.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            stack.topAnchor.constraint(equalTo: effect.topAnchor),
            stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            rim.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            rim.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            rim.topAnchor.constraint(equalTo: content.topAnchor),
            rim.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            recordEdge.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            recordEdge.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            recordEdge.topAnchor.constraint(equalTo: content.topAnchor),
            recordEdge.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        panel.contentView = content
    }

    private func wire() {
        pencil.onPress = { [weak self] in self?.choose(.pencil) }
        eraser.onPress = { [weak self] in self?.choose(.eraser) }
        undoButton.onPress = { [weak self] in self?.controller.undo() }
        redoButton.onPress = { [weak self] in self?.controller.redo() }
        clearButton.onPress = { [weak self] in
            self?.onClearAll?()
            self?.controller.clearAll()
        }
        recordButton.onPress = { [weak self] in self?.toggleRecording() }
        content.onEnter = { [weak self] in self?.hoverEntered() }
        content.onExit = { [weak self] in self?.hoverExited() }
    }

    // MARK: Actions

    private func choose(_ tool: Tool) {
        controller.setTool(tool, display: NSScreen.underPointer?.displayID)
    }

    private func toggleRecording() {
        guard !recordPending else { return }
        let starting = !session.isRecording
        recordPending = true
        // Show the new state now; the session catches up.
        refresh()
        Task { [weak self, session = self.session] in
            if starting { await session.startRecording() } else { await session.stopRecording(reason: "bar") }
            self?.recordPending = false
            self?.refresh()
        }
    }

    // MARK: State

    private func handle(_ change: InkController.Change) {
        switch change {
        case .pen:
            if controller.penOn {
                relocate(to: NSScreen.underPointer)
                slideIn()
            } else {
                scheduleTuck()
            }
        case .display:
            if controller.penOn, let s = screenOfPen(), s != screen {
                relocate(to: s)
                slideIn()
            }
        case .ink, .expired, .tool, .mode, .style:
            break
        }
        updateControls()
    }

    /// Updates the record button and timer. The app delegate calls it on session changes.
    func refresh() {
        updateControls()
        let recording = session.isRecording
        let showTimer = recording || (recordPending && !recording)
        let symbol: String
        if recordPending {
            symbol = recording ? "stop.circle.fill" : "record.circle.fill"
            recordButton.toolTip = recording ? "Stopping…" : "Starting…"
        } else {
            symbol = recording ? "stop.circle.fill" : "record.circle"
            recordButton.toolTip = recording ? "Stop Recording" : "Start Recording"
        }
        recordButton.setSymbol(symbol)
        recordButton.tint = recording || recordPending ? Theme.recordRed : nil
        recordButton.alphaValue = recordPending ? 0.6 : 1
        recordDot.alphaValue = recording ? 1 : 0.45
        updateClock()
        updateRecordEdge()

        if timerGroup.isHidden == showTimer {
            timerGroup.isHidden = !showTimer
            layout()
        }
        if recording, clockTimer == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateClock() }
            }
            t.tolerance = 0.1
            RunLoop.main.add(t, forMode: .common)
            clockTimer = t
        } else if !recording {
            clockTimer?.invalidate()
            clockTimer = nil
        }
    }

    private func updateControls() {
        let on = controller.penOn
        // The selected pencil shows the color of the ink. The eraser stays coral.
        pencil.selectedColor = controller.style.color
        pencil.isSelectedTool = on && controller.tool == .pencil
        eraser.isSelectedTool = on && controller.tool == .eraser
        undoButton.setActive(controller.canUndo)
        redoButton.setActive(controller.canRedo)
        clearButton.setActive(!controller.strokes.isEmpty)
    }

    private func updateClock() {
        let text = session.recordingSince.map { RecordingClock.text(since: $0) } ?? "00:00"
        if timerLabel.stringValue != text { timerLabel.stringValue = text }
    }

    // MARK: Sliding

    func slideIn() {
        cancelTuck()
        move(shown: true, animated: true)
    }

    func tuck() {
        cancelTuck()
        move(shown: false, animated: true)
    }

    private func scheduleTuck() {
        cancelTuck()
        let t = Timer(timeInterval: Self.tuckDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.autoTuck() }
        }
        RunLoop.main.add(t, forMode: .common)
        tuckTimer = t
    }

    private func cancelTuck() {
        tuckTimer?.invalidate()
        tuckTimer = nil
    }

    private func autoTuck() {
        tuckTimer = nil
        // The exit event schedules another try.
        guard !controller.penOn, !mouseOverBar else { return }
        tuck()
    }

    private var mouseOverBar: Bool { NSMouseInRect(NSEvent.mouseLocation, panel.frame, false) }

    private func hoverEntered() {
        cancelTuck()
        if !isShown { slideIn() }
    }

    private func hoverExited() {
        if !controller.penOn { scheduleTuck() }
    }

    /// True when the tucked sliver shows the red recording gradient.
    var recordEdgeVisible: Bool { recordEdge.alphaValue > 0 }

    /// The sliver is red while recording and tucked. Same size, no new window.
    private func updateRecordEdge() {
        let target: CGFloat = session.isRecording && !isShown ? 1 : 0
        guard recordEdge.alphaValue != target else { return }
        recordEdge.alphaValue = target
    }

    private func move(shown: Bool, animated: Bool) {
        isShown = shown
        updateRecordEdge()
        let target = frame(shown: shown, size: panel.frame.size)
        guard target != targetFrame else { return }
        targetFrame = target
        panel.orderFrontRegardless()
        guard animated else {
            panel.setFrame(target, display: true)
            return
        }
        lastSlideStartedAt = CACurrentMediaTime()
        let panel = self.panel
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Theme.slideDuration
            context.timingFunction = CAMediaTimingFunction(name: shown ? .easeOut : .easeIn)
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(target, display: true)
        }
    }

    /// Sizes the panel to its content and puts it where its state says, at once.
    private func layout() {
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let target = frame(shown: isShown, size: size)
        targetFrame = target
        panel.setFrame(target, display: true)
        panel.invalidateShadow()
    }

    /// Moves the bar to another display at once, tucked, so that it slides in
    /// from that display's edge rather than across the desk.
    private func relocate(to newScreen: NSScreen?) {
        guard let newScreen, newScreen != screen else { return }
        screen = newScreen
        let tucked = frame(shown: false, size: panel.frame.size)
        targetFrame = tucked
        panel.setFrame(tucked, display: false)
    }

    private func frame(shown: Bool, size: NSSize) -> NSRect {
        guard let visible = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            return NSRect(origin: panel.frame.origin, size: size)
        }
        let x = shown ? visible.minX + Self.margin : visible.minX - size.width + Self.sliver
        return NSRect(x: x, y: visible.minY + Self.margin, width: size.width, height: size.height)
    }

    private func screenOfPen() -> NSScreen? {
        guard let id = controller.display else { return nil }
        return NSScreen.screens.first { $0.displayID == id }
    }

    private func screensChanged() {
        if let current = screen, !NSScreen.screens.contains(current) { screen = nil }
        if screen == nil { screen = screenOfPen() ?? NSScreen.underPointer }
        layout()
    }

    // MARK: Drawing helpers

    private static func separator() -> NSView {
        let view = SeparatorView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(white: 1, alpha: 0.14).cgColor
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 1),
            view.heightAnchor.constraint(equalToConstant: 18),
        ])
        return view
    }

    /// A stretchable rounded-rect mask for the material.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { @Sendable rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// Elapsed recording time as mm:ss. The menu bar uses it too.
enum RecordingClock {
    static func text(since: Date, now: Date = Date()) -> String {
        let total = max(0, Int(now.timeIntervalSince(since)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

// MARK: - Views

/// A panel that never takes the keyboard.
@MainActor
private final class BarPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The bar's root view. It reports the pointer entering and leaving, also
/// over the tucked sliver.
@MainActor
private final class BarContentView: NSView {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
}

@MainActor
private final class SeparatorView: NSView {}

/// A red gradient over the bar's trailing sliver, the part that stays on
/// screen when the bar is tucked. Clipped to the bar's rounded shape.
@MainActor
private final class RecordingEdgeView: NSView {
    private let gradient = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = FloatingBar.cornerRadius
        layer?.masksToBounds = true
        gradient.colors = [Theme.recordGradientTop.cgColor, Theme.recordGradientBottom.cgColor]
        gradient.startPoint = CGPoint(x: 0.5, y: 1)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        gradient.actions = ["bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(gradient)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        let w = FloatingBar.sliver
        gradient.frame = CGRect(x: bounds.width - w, y: 0, width: w, height: bounds.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A view that draws but never takes clicks.
@MainActor
private final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A 44 x 44 symbol button with a rounded hover background and a coral
/// pill for the selected tool.
@MainActor
final class BarButton: NSButton {
    static let side: CGFloat = 44

    var onPress: (() -> Void)?
    /// The tool that the pen uses now. Coral symbol on a coral pill.
    var isSelectedTool = false { didSet { if oldValue != isSelectedTool { updateLook() } } }
    /// Symbol and pill color when selected.
    var selectedColor: NSColor = Theme.coral { didSet { if oldValue != selectedColor { updateLook() } } }
    /// Symbol color when not selected. Nil is the default white.
    var tint: NSColor? { didSet { if oldValue != tint { updateLook() } } }

    private var symbolName = ""
    private var hovering = false { didSet { if oldValue != hovering { updateLook() } } }
    private var pressed = false { didSet { if oldValue != pressed { updateLook() } } }

    init(symbol: String, tip: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        isBordered = false
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        title = ""
        toolTip = tip
        setAccessibilityLabel(tip)
        target = self
        action = #selector(fire)
        wantsLayer = true
        layer?.cornerRadius = 9
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.side),
            heightAnchor.constraint(equalToConstant: Self.side),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        setSymbol(symbol)
        updateLook()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: Self.side, height: Self.side) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setSymbol(_ name: String) {
        guard name != symbolName else { return }
        symbolName = name
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        image = NSImage(systemSymbolName: name, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(config)
    }

    /// Enables the button, or dims it to 35 percent.
    func setActive(_ active: Bool) {
        guard isEnabled != active else { return }
        isEnabled = active
        alphaValue = active ? 1 : 0.35
        updateLook()
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true
        // Tracks until mouse-up and sends the action if released inside.
        super.mouseDown(with: event)
        pressed = false
    }

    @objc private func fire() { onPress?() }

    private func updateLook() {
        let background: NSColor
        if isSelectedTool {
            background = selectedColor.withAlphaComponent(0.18)
        } else if isEnabled && (hovering || pressed) {
            background = NSColor(white: 1, alpha: pressed ? 0.16 : 0.10)
        } else {
            background = .clear
        }
        layer?.backgroundColor = background.cgColor
        contentTintColor = isSelectedTool ? selectedColor : (tint ?? NSColor(white: 1, alpha: 0.9))
    }
}
