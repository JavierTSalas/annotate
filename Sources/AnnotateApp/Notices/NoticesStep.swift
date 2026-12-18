import AnnotateCore
import SwiftUI

/// The onboarding step with a preview of a banner and of the start sound.
/// macOS asks here, on a click, after the person saw what a banner says.
struct NoticesStep: View {
    let model: OnboardingModel
    @State private var notifier = NoticeCenter.shared

    var body: some View {
        StepLayout(title: title, text: text, note: note, noteTone: notifier.permission == .denied ? .fault : .plain, model: model) {
            NoticesPicture()
        } buttons: {
            NoticesButtons(model: model, permission: notifier.permission)
        }
        .task { await notifier.refresh() }
    }

    private var title: String { notifier.permission == .allowed ? "Banners are on" : OnboardingStep.notices.title }

    private var text: String {
        "A quiet banner when a recording starts and when it is saved, and two soft notes you can hear. The notes never go into the recording."
    }

    private var note: String? {
        switch notifier.permission {
        case .denied: return "macOS hides Annotate's banners. Open Settings to turn them on, or go on without them."
        case .allowed: return nil
        default: return "macOS asks one time. Settings > Sounds & banners changes it later."
        }
    }
}

struct NoticesButtons: View {
    let model: OnboardingModel
    let permission: NoticeCenter.Permission

    var body: some View {
        switch permission {
        case .allowed:
            Button("Next") { model.next() }.buttonStyle(CoralButtonStyle()).keyboardShortcut(.defaultAction)
        case .denied:
            Button("Open System Settings") { NoticeCenter.shared.openSystemSettings() }.buttonStyle(QuietButtonStyle())
            Button("Next") { model.next() }.buttonStyle(CoralButtonStyle()).keyboardShortcut(.defaultAction)
        case .notAsked, .unavailable:
            Button("Not now") { model.next() }.buttonStyle(QuietButtonStyle())
            Button("Turn on") { Self.turnOn(model) }.buttonStyle(CoralButtonStyle()).keyboardShortcut(.defaultAction)
        }
    }

    /// The macOS prompt. Any answer moves the flow on: the person chose.
    static func turnOn(_ model: OnboardingModel) {
        Task { @MainActor in
            await NoticeCenter.shared.requestPermission()
            if model.step == .notices { model.next() }
        }
    }
}

/// Two banners as macOS shows them, and the start sound with its Preview button.
private struct NoticesPicture: View {
    var body: some View {
        ZStack {
            BrandTokens.ground
            VStack(alignment: .trailing, spacing: 8) {
                BannerPreview(BannerPreview.started)
                BannerPreview(BannerPreview.saved, buttons: false)
                Spacer(minLength: 8)
                StartSoundRow()
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(18)
        }
    }
}

/// The shape of the start cue, its notes and its Preview button.
private struct StartSoundRow: View {
    var body: some View {
        HStack(spacing: 12) {
            CueShape(cue: .start).frame(height: 22).clipped()
            VStack(alignment: .leading, spacing: 0) {
                Text("Start sound").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(BrandTokens.text)
                Text(Cue.start.inWords).font(.system(size: 11.5)).foregroundStyle(BrandTokens.textSecondary)
            }
            Spacer(minLength: 8)
            CuePreviewButton(cue: .start).buttonStyle(QuietButtonStyle())
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(BrandTokens.raised))
    }
}
