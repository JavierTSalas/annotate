import AnnotateCore
import AppKit

/// Guided prompts in the playground. A card at the top of the display says
/// what to try next, and moves on when the person does it.
@MainActor
final class PlaygroundCoach {
    enum Step: Int, CaseIterable {
        case draw, undo, eraser, erase, done
    }

    private let controller: InkController
    private let hotkey: String
    private let panel: NSPanel
    private let title = NSTextField(labelWithString: "PLAYGROUND")
    private let body = NSTextField(wrappingLabelWithString: "")
    private let hint = NSTextField(labelWithString: "Nothing here is saved.")
    private(set) var step: Step = .draw
    private var strokeCount = 0

    init(controller: InkController, hotkey: String) {
        self.controller = controller
        self.hotkey = hotkey
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 92),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = Levels.bar
        panel.collectionBehavior = Levels.everywhere
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .darkAqua)

        let effect = NSVisualEffectView(frame: panel.contentRect(forFrameRect: panel.frame))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 16
        effect.layer?.masksToBounds = true
        panel.contentView = effect

        title.font = .systemFont(ofSize: 11, weight: .bold)
        title.textColor = Theme.coral
        body.font = .systemFont(ofSize: 17, weight: .semibold)
        body.textColor = .white
        body.maximumNumberOfLines = 2
        hint.font = .systemFont(ofSize: 11, weight: .regular)
        hint.textColor = NSColor.white.withAlphaComponent(0.55)
        let stack = NSStackView(views: [title, body, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -20),
            stack.centerYAnchor.constraint(equalTo: effect.centerYAnchor),
        ])

        controller.observe { [weak self] change in self?.handle(change) }
    }

    var isShowing: Bool { panel.isVisible }
    /// Capture keeps this card out of the recording.
    var number: Int { panel.windowNumber }
    var prompt: String { body.stringValue }

    func text(for step: Step) -> String {
        switch step {
        case .draw: return "Draw anything. Circle a word on the screen."
        case .undo: return "Undo it: hold \(hotkey) and flick left, or press ⌘Z."
        case .eraser: return "Hold \(hotkey) until the wheel opens. Pick Eraser."
        case .erase: return "Drag across a stroke to erase it."
        case .done: return "You have it. Press Esc to leave the playground."
        }
    }

    private func handle(_ change: InkController.Change) {
        switch change {
        case .mode, .display:
            if controller.mode == .playground { start() } else { panel.orderOut(nil) }
        case .ink, .tool:
            guard controller.mode == .playground, !controller.isDrawing else { return }
            advance()
        default:
            break
        }
    }

    private func start() {
        step = .draw
        strokeCount = 0
        show()
    }

    private func advance() {
        let count = controller.strokes.count
        defer { strokeCount = count }
        let next: Step?
        switch step {
        case .draw: next = count > 0 ? .undo : nil
        case .undo: next = controller.canRedo && count < strokeCount ? .eraser : nil
        case .eraser: next = controller.tool == .eraser ? (count > 0 ? .erase : .done) : nil
        case .erase: next = count < strokeCount ? .done : nil
        case .done: next = nil
        }
        guard let next, next != step else { return }
        step = next
        show()
    }

    private func show() {
        body.stringValue = text(for: step)
        let screen = NSScreen.screens.first { $0.displayID == controller.display } ?? NSScreen.underPointer
        if let frame = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.maxY - panel.frame.height - 24))
        }
        panel.orderFrontRegardless()
    }
}
