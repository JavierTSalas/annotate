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

/// Records the next chord that the person types, in this app only.
@MainActor @Observable
final class HotkeyRecorder {
    private(set) var isRecording = false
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
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? event }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
        heldModifiers = []
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        let mods = HotkeyChord.Modifiers(event.modifierFlags)
        if event.type == .flagsChanged {
            heldModifiers = mods
            return nil
        }
        if event.keyCode == 53, mods.isEmpty { stop(); return nil } // Esc cancels.
        guard let chord = HotkeyChord(macKeyCode: event.keyCode, modifiers: mods) else {
            error = "Annotate cannot use that key. Try a letter or a digit."
            return nil
        }
        do {
            try chord.validate()
            onChord?(chord)
            stop()
        } catch let e as HotkeyChord.ParseError {
            error = e.description
        } catch {}
        return nil
    }
}

/// Key caps for a chord: ⌃ ⌥ A.
struct KeyCaps: View {
    var symbols: [String]
    var size: CGFloat = 56
    var highlighted = false

    var body: some View {
        HStack(spacing: size * 0.16) {
            ForEach(Array(symbols.enumerated()), id: \.offset) { _, symbol in
                Text(symbol)
                    .font(.system(size: symbol.count > 1 ? size * 0.3 : size * 0.4, weight: .medium))
                    .foregroundStyle(BrandTokens.text)
                    .frame(minWidth: size, minHeight: size)
                    .padding(.horizontal, symbol.count > 1 ? 8 : 0)
                    .background(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous)
                        .fill(LinearGradient(colors: [Color(white: 0.2), Color(white: 0.13)], startPoint: .top, endPoint: .bottom))
                        .shadow(color: .black.opacity(0.5), radius: 0, x: 0, y: 2))
                    .overlay(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous)
                        .strokeBorder(highlighted ? BrandTokens.coral : Color.white.opacity(0.1), lineWidth: highlighted ? 2 : 1))
                    .scaleEffect(highlighted ? 0.96 : 1)
            }
        }
        .animation(.easeOut(duration: 0.08), value: highlighted)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(symbols.joined(separator: " "))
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
        .onDisappear { recorder.stop() }
    }

    private var recordingText: String {
        let held = HotkeyChord(modifiers: recorder.heldModifiers, key: "a").symbols.dropLast().joined()
        return held.isEmpty ? "Type shortcut" : held + "…"
    }
}
