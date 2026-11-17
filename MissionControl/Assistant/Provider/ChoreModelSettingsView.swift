import SwiftUI

struct PAModelOption: Identifiable, Equatable { var id: String; var name: String }

/// Settings → AI Provider: a model and reasoning level for each kind of AI work (12 November).
/// Choices list only the selected provider's models; "Same as main model" follows the model above.
struct ChoreModelSettings: View {
    let chores: PAChoreSettings
    let provider: PAProvider
    let catalogue: [PAModelOption]
    let mainModel: String
    /// Email checking keeps its own saved setting (`emailSummaryModel`/`emailSummaryEffort`); this is its only picker.
    var email: EmailSummaryService?

    var body: some View {
        Section("Model and reasoning for each kind of work") {
            row(title: "Chat · quicker replies", detail: "Chat, Review conversations and setup",
                model: groupModel(.chat), effort: groupEffort(.chat), saved: chores.model(.chat, provider: provider))
            if let email {
                row(title: "Email checking", detail: "Assessing new mail and preparing reply drafts",
                    model: emailModel(email), effort: Binding(get: { email.effort }, set: { email.effort = $0 }), saved: email.modelID)
                    .disabled(email.busy)
            }
            row(title: "Background · deeper thinking", detail: "Suggestions, the brief, and keeping memory and context organised",
                model: groupModel(.background), effort: groupEffort(.background), saved: chores.model(.background, provider: provider))
            Text("Higher reasoning is slower and uses more of your plan's allowance. Safety checks before changes always use medium. A change applies to work that starts afterwards.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var mainName: String { catalogue.first { $0.id == mainModel }?.name ?? (mainModel.isEmpty ? "not chosen" : mainModel) }

    /// A saved choice is listed even before the provider's catalogue has loaded, so the
    /// picker never shows "Same as main model" while another model would be used.
    private func options(saved: String) -> [PAModelOption] {
        catalogue.isEmpty && !saved.isEmpty && PAProvider(model: saved) == provider ? [.init(id: saved, name: saved)] : catalogue
    }

    private func row(title: String, detail: String, model: Binding<String>, effort: Binding<String>, saved: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Picker("Model", selection: model) {
                Text("Same as main model (\(mainName))").tag("")
                ForEach(options(saved: saved)) { Text($0.name).tag($0.id) }
            }.labelsHidden().frame(maxWidth: 220)
            Picker("Reasoning", selection: effort) {
                ForEach(PAReasoningEffort.allCases) { Text($0.title).tag($0.rawValue) }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 180)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func groupModel(_ group: PAChoreGroup) -> Binding<String> {
        Binding(get: {
            let saved = chores.model(group, provider: provider)
            return options(saved: saved).contains { $0.id == saved } ? saved : ""
        }, set: { chores.setModel($0, for: group, provider: provider) })
    }
    private func groupEffort(_ group: PAChoreGroup) -> Binding<String> {
        Binding(get: { chores.effort(group).rawValue }, set: { chores.setEffort($0, for: group) })
    }
    /// The saved email model stays as it is until the human picks another; one for the other
    /// provider shows as "Same as main model", which is what email checking then uses.
    private func emailModel(_ email: EmailSummaryService) -> Binding<String> {
        Binding(get: { options(saved: email.modelID).contains { $0.id == email.modelID } ? email.modelID : "" },
                set: { email.modelID = $0 })
    }
}
