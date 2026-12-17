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
                        Text("\(CueTiming.durationMs(cue)) ms")
                    }
                }
            } header: { Text("Sounds") } footer: {
                Text("No sound is in a recording: the start sound ends before capture starts, and the end sound plays after capture stops.")
            }
        }
        .whileShown { await notifier.refresh() }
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

/// 0 to 100, in steps of 5, with the number beside it.
private struct VolumeSlider: View {
    @Binding var volume: Int

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
            Slider(value: Binding(get: { Double(volume) }, set: { volume = Int($0.rounded()) }), in: 0...100, step: 5)
                .frame(width: 150)
            Text("\(volume) %").monospacedDigit().font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                .frame(width: 42, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Volume")
        .accessibilityValue("\(volume) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: volume = min(100, volume + 5)
            case .decrement: volume = max(0, volume - 5)
            @unknown default: break
            }
        }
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
            case .denied: Button("Open Settings") { notifier.openSystemSettings() }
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
