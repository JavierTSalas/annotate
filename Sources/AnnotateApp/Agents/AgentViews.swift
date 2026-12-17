import AnnotateCore
import SwiftUI

/// The Work tab of a session.
struct WorkPanel: View {
    let model: WorkModel
    let review: ReviewModel
    let state: SessionsState
    var body: some View { ScrollView { Text(model.work?.summary?.text ?? "").padding(16) } }
}

/// Settings > Agents.
struct AgentsPane: View {
    let store: SettingsStore
    var state: SessionsState?
    var body: some View { Form { Section("Agents") { Text("Agents") } }.formStyle(CardFormStyle()) }
}

/// The last onboarding step: "Meet your agent".
struct AgentDemoStep: View {
    let model: OnboardingModel
    var body: some View {
        StepLayout(title: model.step.title, text: "", model: model) { BrandTokens.ground } buttons: {
            Button("Start annotating") { model.finish() }.buttonStyle(CoralButtonStyle()).keyboardShortcut(.defaultAction)
        }
    }
}
