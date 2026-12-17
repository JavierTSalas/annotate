import AnnotateCore
import SwiftUI

/// Settings > Smart search: the providers on this Mac, a model, a test and the privacy line.
struct AIPane: View {
    let store: SettingsStore
    var state: SessionsState?
    var body: some View { Form { Section("Provider") { Text("Provider") } }.formStyle(CardFormStyle()) }
}

/// The onboarding step "Make it searchable".
struct SearchableStep: View {
    let model: OnboardingModel
    var body: some View {
        StepLayout(title: model.step.title, text: "", model: model) { BrandTokens.ground } buttons: {
            Button("Not Now") { model.next() }.buttonStyle(QuietButtonStyle())
        }
    }
}
