import AnnotateCore
import AnnotateSpeech
import SwiftUI

/// The optional speech model. "Not now" is a full answer: nothing asks again.
struct SpeechStep: View {
    let model: OnboardingModel
    private var center: SpeechModelCenter { model.speech }

    var body: some View {
        StepLayout(title: title, text: text, note: note, noteTone: SpeechCopy.tone(center.state), model: model) {
            SpeechPicture(center: center)
        } buttons: {
            SpeechButtons(model: model, center: center)
        }
        .onAppear { center.refresh() }
    }

    private var title: String { center.isReady ? "Better transcripts are ready" : "Better transcripts" }

    private var text: String {
        "\(ParakeetModel.name) makes fewer errors in software names and is about 3 times faster. It runs on this Mac, and no audio leaves it."
    }

    private var note: String {
        switch center.state {
        case .absent: return "You can skip this. Annotate then uses Apple's recognizer."
        case .downloading: return "You can go on. The download does not need this window."
        case .ready: return "Your next recording uses it. Settings can remove it."
        case .failed(let reason): return reason
        }
    }
}

/// The words of the step, apart from the view, so that a test can read them.
enum SpeechCopy {
    /// Only a download that failed is a fault.
    static func tone(_ state: SpeechModelCenter.State) -> StepNoteTone {
        if case .failed = state { return .fault }
        return .plain
    }
}

private struct SpeechButtons: View {
    let model: OnboardingModel
    let center: SpeechModelCenter

    var body: some View {
        switch center.state {
        case .ready:
            next
        case .downloading:
            Button("Cancel") { center.cancel() }.buttonStyle(QuietButtonStyle())
                .help("Stops the download. It can go on later from where it stopped.")
            next
        case .absent, .failed:
            Button("Not now") { model.next() }.buttonStyle(QuietButtonStyle())
            Button(SpeechModelCopy.button(center)) { center.download() }
                .buttonStyle(CoralButtonStyle()).keyboardShortcut(.defaultAction)
        }
    }

    private var next: some View {
        Button("Next") { model.next() }.buttonStyle(CoralButtonStyle()).keyboardShortcut(.defaultAction)
    }
}

/// The same sentence, written by both, and under it the facts or the progress.
private struct SpeechPicture: View {
    let center: SpeechModelCenter

    var body: some View {
        ZStack {
            BrandTokens.ground
            VStack(alignment: .leading, spacing: 10) {
                // Both lines are real results of one test sentence.
                HeardLine(who: "Apple's recognizer", before: "We moved the tables over to ", word: "posters", right: false)
                HeardLine(who: ParakeetModel.name, before: "We moved the tables over to ", word: "Postgres", right: true)
                Spacer(minLength: 4)
                Group {
                    if case .downloading(let p) = center.state {
                        DownloadBar(progress: p, total: center.downloadBytes)
                    } else {
                        SpeechFacts(size: SpeechModelCopy.megabytes(center.downloadBytes), ready: center.isReady)
                    }
                }
                .frame(height: 40, alignment: .bottom)
            }
            .padding(.horizontal, 22).padding(.vertical, 20)
        }
    }
}

private struct HeardLine: View {
    let who: String
    let before: String
    let word: String
    let right: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(who).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(right ? BrandTokens.coralText : BrandTokens.textTertiary)
            HStack(spacing: 0) {
                Text(before).foregroundStyle(BrandTokens.textSecondary)
                Text(word).fontWeight(.semibold).foregroundStyle(right ? BrandTokens.text : BrandTokens.textTertiary)
                    .strikethrough(!right, color: BrandTokens.textTertiary)
            }
            .font(.system(size: 15))
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(BrandTokens.raised))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(who) writes: \(before)\(word). \(right ? "That is right." : "That is wrong.")")
    }
}

private struct SpeechFacts: View {
    let size: String
    let ready: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if ready {
                fact("checkmark.circle.fill", "On this Mac", "in Annotate's folder")
            } else {
                fact("arrow.down.circle", "\(size), one time", "kept in Annotate's folder")
            }
            Spacer(minLength: 12)
            fact("shippingbox", ParakeetModel.host, "from FluidInference")
            Spacer(minLength: 12)
            fact("lock", "No audio leaves", "this Mac")
        }
    }

    private func fact(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(BrandTokens.coral).frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(BrandTokens.text)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(BrandTokens.textSecondary)
            }
            .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}

/// The bar and the bytes. Onboarding and Settings use it.
struct DownloadBar: View {
    let progress: SpeechModelProgress
    let total: Int64
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var words: String { SpeechModelCopy.progress(progress, total: total) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(words).monospacedDigit()
                Spacer(minLength: 8)
                if progress.phase == .downloading { Text("\(Int(progress.fraction * 100))%").monospacedDigit() }
            }
            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.textSecondary)
            GeometryReader { g in
                Capsule().fill(Palette.lane)
                    .overlay(alignment: .leading) {
                        Capsule().fill(BrandTokens.coral).frame(width: max(6, g.size.width * progress.fraction))
                            .animation(reduceMotion ? nil : .linear(duration: 0.1), value: progress.fraction)
                    }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Download of \(ParakeetModel.name)")
        .accessibilityValue(progress.phase == .downloading ? "\(Int(progress.fraction * 100)) percent" : words)
    }
}
