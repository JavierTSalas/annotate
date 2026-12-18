import AnnotateCore
import SwiftUI

/// Settings > Sounds & banners: the banners, the sounds, and a Preview button for each sound.
struct NoticesPane: View {
    let store: SettingsStore
    @State private var notifier = NoticeCenter.shared

    var body: some View {
        Form {
            Section {
                BannerPreview(BannerPreview.started, style: .window)
                    .padding(.vertical, 4)
                NotificationPermissionRow(notifier: notifier)
                Toggle(isOn: store.binding(\.notifyRecording)) {
                    Text("Recording starts and is saved")
                    Text("“Saved” has Open and Show in Finder.")
                }
                Toggle(isOn: store.binding(\.notifyTranscript)) {
                    Text("Transcript is ready")
                }
                Toggle(isOn: store.binding(\.notifyNewWords)) {
                    Text("New words in the dictionary")
                    Text("Names the words that an agent or Annotate learned, with Review.")
                }
                Toggle(isOn: store.binding(\.notifySyncFailure)) {
                    Text("A session did not sync")
                }
            } header: { Text("Banners") } footer: {
                Text("Banners are silent and follow Focus. When the Annotate window is in front, the same words show in it instead. One banner for each event.")
            }

            Section {
                Toggle(isOn: store.binding(\.soundCues)) {
                    Text("Play sounds")
                    Text("Two soft notes up when a recording starts, and down when it ends.")
                }
                LabeledContent {
                    VolumeSlider(volume: store.binding(\.soundVolume))
                } label: {
                    Text("Volume")
                    Text("A share of the Mac's volume.")
                }
                .disabled(!store.settings.soundCues)
                Toggle(isOn: store.binding(\.soundOnMoment)) {
                    Text("Tick when a moment is saved")
                    Text("Your microphone can hear it.")
                }
                .disabled(!store.settings.soundCues)
                ForEach(Cue.allCases, id: \.self) { cue in
                    LabeledContent {
                        CuePreviewButton(cue: cue)
                    } label: {
                        Text(CueSynth.label(cue))
                        Text(cue.inWords)
                    }
                }
            } header: { Text("Sounds") } footer: {
                Text("No sound is in a recording: the start sound ends before capture starts, and the end sound plays after capture stops.")
            }
        }
        .whileShown { await notifier.refresh() }
    }
}

extension Cue {
    /// How it sounds, for a person who has not heard it. A test holds it to the notes of the cue.
    var inWords: String {
        switch self {
        case .start: return "Two soft notes, going up"
        case .stop: return "Two soft notes, going down"
        case .moment: return "One quiet tick"
        case .newWords: return "One high note"
        case .error: return "Two low notes"
        case .done: return "Three notes, going up"
        }
    }
}

/// Plays one cue on a click. The only way a cue plays outside its event.
struct CuePreviewButton: View {
    let cue: Cue
    var label = "Preview"
    @State private var playing = false

    var body: some View {
        Button {
            let ms = CuePlayer.shared.preview(cue)
            playing = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(max(ms, 150)))
                playing = false
            }
        } label: {
            Label(label, systemImage: playing ? "speaker.wave.2.fill" : "play.fill")
                .contentTransition(.symbolEffect(.replace))
        }
        .accessibilityLabel("\(label) the sound: \(CueSynth.label(cue))")
        .accessibilityHint("Plays the sound once, at the volume of Settings.")
    }
}

/// 0 to 100, in steps of 5, with the number beside it. Drawn with the colours of the design system:
/// a lane, a coral fill and a knob with a line, so that it shows on a light and a dark card.
private struct VolumeSlider: View {
    @Binding var volume: Int

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
            LevelTrack(volume: $volume).frame(width: 150, height: 20)
            Text("\(volume) %").monospacedDigit().font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                .frame(width: 42, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Volume")
        .accessibilityValue("\(volume) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: volume = VolumeStep.nudge(volume, by: 1)
            case .decrement: volume = VolumeStep.nudge(volume, by: -1)
            @unknown default: break
            }
        }
    }
}

/// The steps of the volume: 5 for each arrow key or VoiceOver swipe, 0 to 100.
enum VolumeStep {
    static func nudge(_ volume: Int, by steps: Int) -> Int {
        // Down from a value off the grid goes to the grid line below it first.
        let base = steps < 0 ? (volume + 4) / 5 : volume / 5
        return min(100, max(0, (base + steps) * 5))
    }

    /// The step of a key: right and up raise, left and down lower, Home and End go to the ends.
    static func apply(_ key: KeyEquivalent, to volume: Int) -> Int? {
        switch key {
        case .rightArrow, .upArrow: return nudge(volume, by: 1)
        case .leftArrow, .downArrow: return nudge(volume, by: -1)
        case .home: return 0
        case .end: return 100
        default: return nil
        }
    }
}

/// The lane takes a drag, the arrow keys (with a coral ring while it has the focus) and VoiceOver.
private struct LevelTrack: View {
    @Binding var volume: Int
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { g in
            let width: CGFloat = g.size.width
            let x: CGFloat = width * CGFloat(volume) / 100
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.lane).frame(height: 4)
                Capsule().fill(Palette.coral).frame(width: max(4, x), height: 4)
                Circle().fill(Color.white)
                    .overlay(Circle().strokeBorder(Palette.stroke))
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
                    .frame(width: 16, height: 16)
                    .offset(x: min(max(0, x - 8), width - 16))
            }
            .frame(height: g.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                volume = Self.step(drag.location.x / max(1, width))
            })
        }
        .padding(.horizontal, 3)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(focused ? Palette.coral : Color.clear, lineWidth: 2))
        .focusable(enabled)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end]) { press in
            guard let next = VolumeStep.apply(press.key, to: volume) else { return .ignored }
            volume = next
            return .handled
        }
        .opacity(enabled ? 1 : 0.4)
    }

    /// A place on the track as a volume, in steps of 5.
    static func step(_ fraction: CGFloat) -> Int {
        let clamped: CGFloat = min(1, max(0, fraction))
        return Int((clamped * 20).rounded()) * 5
    }
}

/// What macOS allows, and the button that changes it.
struct NotificationPermissionRow: View {
    let notifier: NoticeCenter

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "bell.badge").font(.title3).frame(width: 28).foregroundStyle(Palette.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Notifications")
                Text(detail).font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            StateLabel(text: label, good: notifier.permission == .allowed)
            switch notifier.permission {
            case .notAsked: Button("Allow") { Task { await notifier.requestPermission() } }
            case .denied: Button("Open System Settings") { notifier.openSystemSettings() }
            case .allowed, .unavailable: EmptyView()
            }
        }
    }

    private var label: String {
        switch notifier.permission {
        case .allowed: return "Allowed"
        case .denied: return "Off"
        case .notAsked: return "Not asked"
        case .unavailable: return "Unavailable"
        }
    }

    private var detail: String {
        switch notifier.permission {
        case .denied: return "macOS hides Annotate's banners. Turn them on in System Settings."
        case .unavailable: return "This copy of Annotate is not an app bundle, so it shows no banners."
        default: return "Banners when a recording starts and ends."
        }
    }
}
