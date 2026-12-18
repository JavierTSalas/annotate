import AnnotateCore
import SwiftUI

/// Onboarding fills the main window: the brand header, a line of ink for the progress,
/// then the step. The sidebar and the pages wait under it, hidden.
struct OnboardingView: View {
    @Bindable var model: OnboardingModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // A close of the window keeps the step, so each step needs a way out.
            StepHeader(step: model.step, skip: model.step == .draw ? nil : { model.finish() })
                .padding(.bottom, 22)
            ZStack {
                stepBody.id(model.step).transition(BrandTokens.stepTransition(reduceMotion: reduceMotion))
            }
            .animation(BrandTokens.stepChange(reduceMotion: reduceMotion), value: model.step)
        }
        .modifier(OnboardingFrame())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Welcome to Annotate")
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

/// The room and colors of onboarding. It takes the whole window, in the appearance of the
/// app. The step stays readable on a wide window: at most `maxWidth`, in the middle.
struct OnboardingFrame: ViewModifier {
    static let maxWidth: CGFloat = 960

    func body(content: Content) -> some View {
        content
            .frame(minWidth: 0, maxWidth: Self.maxWidth, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 40)
            .padding(.top, 52)
            .padding(.bottom, 28)
            .fills()
            .background(OnboardingPaper().background(BrandTokens.surface))
            .foregroundStyle(BrandTokens.text)
            .tint(BrandTokens.coral)
    }
}

/// The mark and the name, "STEP 2 OF 12", and a line of ink that grows with each step.
struct StepHeader: View {
    let step: OnboardingStep
    /// Ends onboarding from this step. Nil shows no button: the first step has its own.
    var skip: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                AnnotateMark(lineWidth: 2.6).frame(width: 22, height: 22)
                Text("Annotate").font(.system(size: 15, weight: .semibold)).foregroundStyle(BrandTokens.text)
                Spacer()
                if let skip {
                    Button("Skip setup", action: skip)
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(BrandTokens.textTertiary)
                        .help("Close and start using Annotate. Settings has every option.")
                        .padding(.trailing, 10)
                }
                Text("STEP \(step.number) OF \(OnboardingStep.count)")
                    .font(BrandTokens.label)
                    .tracking(12 * 0.14)
                    .foregroundStyle(BrandTokens.textSecondary)
                    .contentTransition(.numericText())
                    .accessibilityLabel("Step \(step.number) of \(OnboardingStep.count)")
            }
            ZStack {
                InkLine(seed: 7).stroke(BrandTokens.line(light: 0.1, dark: 0.14), style: InkLine.style(2))
                InkLine(seed: 7)
                    .trim(from: 0, to: CGFloat(step.number) / CGFloat(OnboardingStep.count))
                    .stroke(BrandTokens.coral, style: InkLine.style(3))
            }
            .frame(height: 8)
            .animation(reduceMotion ? nil : .spring(response: 0.55, dampingFraction: 0.82), value: step)
            .accessibilityHidden(true)
        }
    }
}

/// The line under the text of a step: plain text, a quiet hint, or a fault.
/// Only a fault is coral, so a red line always means that something needs the person.
enum StepNoteTone: Equatable {
    case plain, quiet, fault

    var color: Color {
        switch self {
        case .plain: return BrandTokens.textSecondary
        case .quiet: return BrandTokens.textTertiary
        case .fault: return BrandTokens.coralText
        }
    }
}

/// The shared layout of a step: a picture, a title, a line of text, buttons.
struct StepLayout<Picture: View, Buttons: View>: View {
    let title: String
    let text: String
    var note: String? = nil
    /// How the note reads. Coral is for a fault alone.
    var noteTone: StepNoteTone = .plain
    var showsBack = true
    let model: OnboardingModel
    @ViewBuilder var picture: Picture
    @ViewBuilder var buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The picture takes the room of the window, so the buttons always stay in view.
            picture
                .frame(maxWidth: .infinity, minHeight: 120, idealHeight: 208, maxHeight: 440)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(BrandTokens.hairline))
            Text(title)
                .font(BrandTokens.pageTitle)
                .foregroundStyle(BrandTokens.text)
                .tracking(-28 * 0.015)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 24)
            TitleInk().padding(.top, 4)
            Text(text)
                .font(BrandTokens.body)
                .lineSpacing(15 * 0.5 - 4)
                .foregroundStyle(BrandTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.top, 8)
            if let note {
                Text(note)
                    .font(.system(size: 13))
                    .foregroundStyle(noteTone.color)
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
