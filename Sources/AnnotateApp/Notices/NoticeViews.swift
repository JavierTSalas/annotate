import AnnotateCore
import SwiftUI

/// The banners that show inside the window, when it is in front.
struct NoticeToasts: View {
    let state: SessionsState
    var body: some View { EmptyView() }
}

/// Settings > Sounds & banners.
struct NoticesPane: View {
    let store: SettingsStore
    var body: some View { Form { Section("Sounds") { Text("Sounds") } }.formStyle(CardFormStyle()) }
}

/// The onboarding step with a preview of a banner and of the start sound.
struct NoticesStep: View {
    let model: OnboardingModel
    var body: some View {
        StepLayout(title: model.step.title, text: "", model: model) { BrandTokens.ground } buttons: {
            Button("Not Now") { model.next() }.buttonStyle(QuietButtonStyle())
        }
    }
}
