import AnnotateCore
import SwiftUI

// MARK: 5. System audio

/// Step 5: System Audio Recording, so the recording has the other people in the call.
///
/// macOS has no API that reads this permission, and a tap without it gives
/// silence. So the step opens the tap, and the bars show what Annotate hears.
/// Next works in every state: the check is a help, not a gate.
struct SystemAudioStep: View {
    let model: OnboardingModel

    private var state: SystemAudioState { model.permissions.systemAudio }

    var body: some View {
        StepLayout(title: "Allow System Audio", text: SystemAudioCopy.text(state),
                   note: SystemAudioCopy.note(state), model: model) {
            SystemAudioPicture(state: state, level: model.permissions.systemAudioLevel)
        } buttons: {
            SystemAudioButtons(model: model, state: state)
        }
        .onChange(of: state) { _, new in
            if new == .heard { model.systemAudioHeard() }
        }
    }
}

/// The words of the step, one set for each `SystemAudioState`.
enum SystemAudioCopy {
    static func text(_ state: SystemAudioState) -> String {
        switch state {
        case .unknown:
            return "Annotate records the sound of your Mac. The recording then has the other people in the call. macOS asks one time."
        case .listening:
            return "Play any sound, for example a video. The bars move when Annotate hears your Mac."
        case .heard:
            return "Annotate hears your Mac. The call records on its own track."
        case .failed:
            return "Annotate cannot listen to this Mac now. You can allow it later in Settings."
        }
    }

    static func note(_ state: SystemAudioState) -> String? {
        switch state {
        case .listening: return "No bars with a sound? Open System Settings."
        case .heard: return "Access works."
        case .unknown, .failed: return nil
        }
    }
}

/// The buttons of the step. No state has a disabled button.
private struct SystemAudioButtons: View {
    let model: OnboardingModel
    let state: SystemAudioState

    var body: some View {
        switch state {
        case .unknown:
            Button("Not Now") { model.next() }.buttonStyle(QuietButtonStyle())
            Button("Allow System Audio") { model.allowSystemAudio() }
                .buttonStyle(CoralButtonStyle())
                .keyboardShortcut(.defaultAction)
        case .listening, .failed:
            Button("Open System Settings") { model.openSystemAudioSettings() }.buttonStyle(QuietButtonStyle())
            nextButton
        case .heard:
            nextButton
        }
    }

    private var nextButton: some View {
        Button("Next") { model.next() }
            .buttonStyle(CoralButtonStyle())
            .keyboardShortcut(.defaultAction)
    }
}

/// Two tracks, as in the microphone step. Here "Others" is the live one.
private struct SystemAudioPicture: View {
    let state: SystemAudioState
    let level: Double

    var body: some View {
        ZStack(alignment: .leading) {
            BrandTokens.ground
            VStack(alignment: .leading, spacing: 18) {
                TrackRow(name: "Me", color: BrandTokens.line(light: 0.4, dark: 0.55), live: nil, seed: 1)
                TrackRow(name: "Others", color: BrandTokens.coral, live: live, seed: 7)
                Text(caption)
                    .font(.system(size: 13)).foregroundStyle(BrandTokens.textTertiary)
            }
            .padding(.horizontal, 26)
        }
    }

    /// Nil shows the idle wave. A number follows the sound of the Mac.
    private var live: Double? {
        switch state {
        case .listening, .heard: return level
        case .unknown, .failed: return nil
        }
    }

    private var caption: String {
        state == .heard ? "Annotate hears your Mac." : "Others: every sound of your Mac, on its own track."
    }
}

/// A name and its moving bars.
struct TrackRow: View {
    let name: String
    let color: Color
    let live: Double?
    let seed: Double

    var body: some View {
        HStack(spacing: 16) {
            Text(name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(BrandTokens.label(color))
                .frame(width: 56, alignment: .leading)
            Waveform(color: color, live: live, seed: seed).frame(height: 34)
        }
    }
}
