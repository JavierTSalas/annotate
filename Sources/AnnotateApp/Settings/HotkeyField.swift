import AnnotateCore
import AppKit
import Observation
import SwiftUI

extension HotkeyChord.Modifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.command) { insert(.command) }
    }
}

/// The parts of a key event that the hotkey views need. `NSEvent` is not `Sendable`.
struct KeyPress: Sendable {
    enum Kind: Sendable { case down, up, flags }
    var kind: Kind
    var keyCode: UInt16
    var modifiers: HotkeyChord.Modifiers
    var isRepeat: Bool

    init(_ event: NSEvent) {
        switch event.type {
        case .keyDown: kind = .down
        case .keyUp: kind = .up
        default: kind = .flags
        }
        keyCode = event.keyCode
        modifiers = HotkeyChord.Modifiers(event.modifierFlags)
        isRepeat = kind == .down && event.isARepeat
    }
}

/// Records the next chord that the person types, in this app only.
@MainActor @Observable
final class HotkeyRecorder {
    private(set) var isRecording = false { didSet { Self.isCapturing = isRecording } }
    /// True while a field waits for a chord, so that the window leaves the keys alone.
    private(set) static var isCapturing = false
    /// The modifiers held now, for live feedback while recording.
    private(set) var heldModifiers: HotkeyChord.Modifiers = []
    private(set) var error: String?

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var onChord: ((HotkeyChord) -> Void)?

    func start(onChord: @escaping (HotkeyChord) -> Void) {
        stop()
        self.onChord = onChord
        error = nil
        heldModifiers = []
        isRecording = true
        // The global hotkey would take its own chord before this recorder sees it.
        LiveApp.pauseHotkey()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            let press = KeyPress(event)
            let consumed = MainActor.assumeIsolated { self?.handle(press) ?? false }
            return consumed ? nil : event
        }
    }

    func stop() {
        guard monitor != nil || isRecording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
        heldModifiers = []
        LiveApp.resumeHotkey()
    }

    /// Returns true when the event is used up.
    private func handle(_ event: KeyPress) -> Bool {
        let mods = event.modifiers
        if event.kind == .flags {
            heldModifiers = mods
            return true
        }
        if event.keyCode == 53, mods.isEmpty { stop(); return true } // Esc cancels.
        guard let chord = HotkeyChord(macKeyCode: event.keyCode, modifiers: mods) else {
            error = "Annotate cannot use that key. Try a letter or a digit."
            return true
        }
        do {
            try chord.validate()
            onChord?(chord)
            stop()
            if !LiveApp.resumeHotkey() {
                error = "Another app uses \(chord.displayString). Choose another shortcut."
            }
        } catch let e as HotkeyChord.ParseError {
            error = e.description
        } catch {}
        return true
    }
}

/// Key caps for a chord: ⌃ ⌥ A. Each cap lights on its own as its key goes down.
struct KeyCaps: View {
    var symbols: [String]
    var lit: [Bool] = []
    var size: CGFloat = 56
    /// Recording a new chord: the caps pulse.
    var waiting = false

    var body: some View {
        HStack(spacing: size * 0.16) {
            ForEach(Array(symbols.enumerated()), id: \.offset) { item in
                KeyCap(symbol: item.element, size: size, lit: isLit(item.offset), waiting: waiting)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(symbols.joined(separator: " "))
    }

    private func isLit(_ index: Int) -> Bool { index < lit.count && lit[index] }
}

/// One key cap. It sinks and turns coral while its key is down.
struct KeyCap: View {
    var symbol: String
    var size: CGFloat
    var lit: Bool
    var waiting: Bool = false
    @State private var pulse = false

    private var isWord: Bool { symbol.count > 1 }
    private var fontSize: CGFloat { isWord ? size * 0.3 : size * 0.4 }
    private var radius: CGFloat { size * 0.2 }
    private var borderColor: Color {
        if lit { return BrandTokens.coral }
        return waiting && pulse ? BrandTokens.coral.opacity(0.7) : Color.white.opacity(0.1)
    }
    /// A key cap is dark in both modes, so its legend is light in both.
    static let legend = Color(white: 0.96)
    private var borderWidth: CGFloat { lit || waiting ? 2 : 1 }
    private var top: Color { lit ? Color(white: 0.16) : Color(white: 0.2) }
    private var fill: LinearGradient {
        LinearGradient(colors: [top, Color(white: 0.13)], startPoint: .top, endPoint: .bottom)
    }
    private var shadowY: CGFloat { lit ? 0 : 2 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Text(symbol)
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(lit ? BrandTokens.coral : KeyCap.legend)
            .frame(minWidth: size, minHeight: size)
            .padding(.horizontal, isWord ? 8 : 0)
            .background(shape.fill(fill).shadow(color: Color.black.opacity(0.5), radius: 0, x: 0, y: shadowY))
            .overlay(shape.strokeBorder(borderColor, lineWidth: borderWidth))
            .offset(y: lit ? 2 : 0)
            .scaleEffect(lit ? 0.97 : 1)
            .animation(.easeOut(duration: 0.06), value: lit)
            .animation(waiting ? .easeInOut(duration: 0.7).repeatForever() : .default, value: pulse)
            .onAppear { if waiting { pulse = true } }
    }
}

/// The hotkey row of the Settings window: shows the chord, click to record a new one.
struct HotkeyField: View {
    @State private var recorder = HotkeyRecorder()
    let store: SettingsStore

    private var chord: HotkeyChord { (try? HotkeyChord(parsing: store.settings.hotkey)) ?? .default }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    if recorder.isRecording { recorder.stop() } else {
                        recorder.start { chord in store.update { $0.hotkey = chord.description } }
                    }
                } label: {
                    Text(recorder.isRecording ? recordingText : chord.displayString)
                        .font(.system(size: 13, weight: .medium, design: recorder.isRecording ? .default : .rounded))
                        .frame(minWidth: 96)
                }
                .buttonStyle(.bordered)
                .tint(recorder.isRecording ? .accentColor : nil)
                if chord != .default {
                    Button("Reset") { store.update { $0.hotkey = HotkeyChord.default.description } }
                        .buttonStyle(.borderless)
                }
            }
            if let error = recorder.error {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onPageHide { recorder.stop() }
    }

    private var recordingText: String {
        let held = HotkeyChord(modifiers: recorder.heldModifiers, key: "a").symbols.dropLast().joined()
        return held.isEmpty ? "Type shortcut" : held + "…"
    }
}
