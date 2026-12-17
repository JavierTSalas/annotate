import AnnotateCore
import SwiftUI

struct OnboardingView: View {
    @Bindable var model: OnboardingModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(step: model.step)
                .padding(.bottom, 20)
            ZStack {
                stepBody.id(model.step).transition(.opacity)
            }
            .animation(BrandTokens.stepChange(reduceMotion: reduceMotion), value: model.step)
        }
        .modifier(OnboardingFrame())
    }

    @ViewBuilder private var stepBody: some View {
        switch model.step {
        case .draw: DrawStep(model: model)
        case .hotkey: HotkeyStep(model: model)
        case .screenRecording: ScreenRecordingStep(model: model)
        case .microphone: MicrophoneStep(model: model)
        case .systemAudio: SystemAudioStep(model: model)
        case .speech: SpeechStep(model: model)
        case .context: ContextStep(model: model)
        case .drive: DriveStep(model: model)
        case .searchable: SearchableStep(model: model)
        case .notices: NoticesStep(model: model)
        case .meetTip: MeetTipStep(model: model)
        case .agent: AgentDemoStep(model: model)
        }
    }
}

/// The size, margins and colors of the onboarding window. It follows the
/// appearance of the app: the system, or the one that Settings > General picks.
struct OnboardingFrame: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 32)
            .padding(.top, 52)
            .padding(.bottom, 28)
            .frame(width: 560, height: 520, alignment: .topLeading)
            .background(BrandTokens.surface)
            .foregroundStyle(BrandTokens.text)
            .tint(BrandTokens.coral)
    }
}

/// Progress dots and "STEP 2 OF 9".
struct StepHeader: View {
    let step: OnboardingStep

    var body: some View {
        HStack {
            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases, id: \.self) { s in
                    Capsule()
                        .fill(s == step ? BrandTokens.coral : (s.number < step.number ? BrandTokens.line(light: 0.35, dark: 0.45) : BrandTokens.line(light: 0.14, dark: 0.18)))
                        .frame(width: s == step ? 24 : 6, height: 6)
                }
            }
            .animation(BrandTokens.easeOut, value: step)
            Spacer()
            Text("STEP \(step.number) OF \(OnboardingStep.count)")
                .font(BrandTokens.label)
                .tracking(12 * 0.14)
                .foregroundStyle(BrandTokens.textSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(step.number) of \(OnboardingStep.count)")
    }
}

/// The shared layout of a step: a picture, a title, a line of text, buttons.
struct StepLayout<Picture: View, Buttons: View>: View {
    let title: String
    let text: String
    var note: String? = nil
    /// A hint, not a result: the quiet text colour.
    var noteIsQuiet = false
    var showsBack = true
    let model: OnboardingModel
    @ViewBuilder var picture: Picture
    @ViewBuilder var buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            picture
                .frame(maxWidth: .infinity)
                .frame(height: 208)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(BrandTokens.hairline))
            Text(title)
                .font(BrandTokens.title)
                .foregroundStyle(BrandTokens.text)
                .tracking(-22 * 0.015)
                .padding(.top, 24)
            Text(text)
                .font(BrandTokens.body)
                .lineSpacing(15 * 0.5 - 4)
                .foregroundStyle(BrandTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            if let note {
                Text(note)
                    .font(.system(size: 13))
                    .foregroundStyle(noteIsQuiet ? BrandTokens.textTertiary : BrandTokens.coralText)
                    .padding(.top, 6)
                    .transition(.opacity)
            }
            Spacer(minLength: 12)
            HStack(spacing: 12) {
                if model.step == .draw {
                    Button("Skip setup") { model.finish() }
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(BrandTokens.textTertiary)
                        .help("Close and start using Annotate. Settings has every option.")
                } else if showsBack {
                    Button("Back") { model.back() }
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(BrandTokens.textTertiary)
                        .keyboardShortcut(.leftArrow, modifiers: [.command])
                }
                Spacer()
                buttons
            }
        }
    }
}
