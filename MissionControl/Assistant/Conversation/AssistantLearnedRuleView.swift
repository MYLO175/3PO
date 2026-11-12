import SwiftUI

/// Receipt for instructions the human told 3PO in this turn, in the green done-card style.
/// State is read from the canonical learned-guidance records, so Disable/Restore elsewhere shows here.
struct AssistantLearnedRuleView: View {
    @Environment(\.workspacePalette) private var palette
    @Bindable var model: DashboardModel
    var turn: AssistantTurn
    @State private var opening: InstructionPageRequest?
    private struct InstructionPageRequest: Identifiable { var id: String }
    var body: some View {
        if let rules = turn.learnedRules, !rules.isEmpty {
            let memory = model.assistant.memory
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            VStack(alignment: .leading, spacing: 10) {
                Text(rules.count == 1 ? "Instruction" : "Instructions").font(.system(size: 10, weight: .bold)).tracking(1.2).textCase(.uppercase)
                    .foregroundStyle(Color.green)
                ForEach(rules) { rule in row(rule, memory: memory) }
            }.padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.1), in: shape)
                .overlay(shape.strokeBorder(Color.green.opacity(0.45)))
                .sheet(item: $opening) { request in ContextPagesView(model: model, registration: model.inference.activeID, pageID: request.id) }
        }
    }
    @ViewBuilder private func row(_ rule: AssistantLearnedRule, memory: PAMemoryStore) -> some View {
        let state = PAInstructionRules.state(rule, memory: memory)
        let owned = rule.destinations.allSatisfy { destination in memory.records.contains { $0.id == destination.memoryID && $0.registration == model.inference.activeID } }
        let names = rule.destinations.map(\.title).joined(separator: ", ")
        let undone = state == .undone
        VStack(alignment: .leading, spacing: 5) {
            Label(PAProse.display(rule.text), systemImage: undone ? "arrow.uturn.backward.circle" : rule.operation == .disabled ? "minus.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(undone ? Color.secondary : Color.green).textSelection(.enabled)
            Text(caption(rule, names: names, state: state)).font(.caption).foregroundStyle(.secondary)
            if owned {
                HStack(spacing: 8) {
                    if state != .changed {
                        Button(undone ? "Redo" : "Undo", systemImage: undone ? "arrow.uturn.forward" : "arrow.uturn.backward") {
                            PAInstructionRules.setUndone(rule, undone: !undone, memory: memory)
                        }
                    }
                    let pages = rule.destinations.reduce(into: [AssistantLearnedRule.Destination]()) { result, value in if !result.contains(where: { $0.page == value.page }) { result.append(value) } }
                    if pages.count == 1, let page = pages.first {
                        Button("Open " + pageName(page)) { opening = .init(id: page.page) }
                    } else {
                        Menu("Open instructions") { ForEach(pages, id: \.page) { page in Button(pageName(page)) { opening = .init(id: page.page) } } }.fixedSize()
                    }
                }.buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
            }
        }
    }
    private func pageName(_ destination: AssistantLearnedRule.Destination) -> String {
        destination.page == "instructions:calendars" ? "Calendar guide" : destination.title
    }
    private func caption(_ rule: AssistantLearnedRule, names: String, state: PAInstructionRules.State) -> String {
        switch (rule.operation, state) {
        case (_, .changed): return "Changed since in " + names + "."
        case (.added, .undone): return "Undone. No longer in " + names + "."
        case (.added, _): return "Added to " + names + ". Applies from the next decision."
        case (.replaced, .undone): return "Undone. Turned off in " + names + "."
        case (.replaced, _): return "Changed in " + names + "."
        case (.disabled, .undone): return "Undone. Followed again in " + names + "."
        case (.disabled, _): return "Turned off in " + names + "."
        }
    }
}
