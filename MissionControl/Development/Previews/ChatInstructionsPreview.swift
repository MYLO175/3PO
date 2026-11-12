#if DEBUG
import SwiftUI

/// `--preview-chat-approval --lab-chat-instructions`: the real chat with three made-up messages that
/// told 3PO standing preferences, each reply carrying its instruction receipt. The rules are saved
/// through the real path into in-memory storage; sources, helpers and AI never start.
struct ChatInstructionsPreview: View {
    @Bindable var model: DashboardModel
    @State private var seeded = false
    var body: some View {
        let registration = model.inference.activeID
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("What to check").font(.headline)
                Text("• Each reply has a green Instruction card: the rule, where it went (page names, no internal IDs), Undo and Open.")
                Text("• Undo turns the rule off: it leaves the live Review guide below. Redo brings it back.")
                Text("• The first card says its rule changed since: the third message replaced it.")
                Text("• Open shows the instruction page. Nothing here starts AI or reads sources.")
                Text("Live Review guide (what the next Review decision reads):").font(.caption.weight(.semibold)).padding(.top, 4)
                ScrollView { Text(registration.isEmpty ? "" : model.emailSummaries.policy(registration).text).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 90)
            }.font(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            AssistantPanel(model: model, assistant: model.assistant, readingMode: .constant(false))
        }.padding(20).frame(minWidth: 650, minHeight: 760).preferredColorScheme(.dark)
            .task {
                guard !seeded else { return }; seeded = true
                // The preview has no saved account; an in-memory fictional owner lets the sample chat open.
                if model.inference.activeID.isEmpty { model.inference.useChatGPTForFictionalEvaluation(); model.chatGPT.activeID = "fictional-chat-preview" }
                do { model.assistant.seedChatInstructionsPreview(try Self.turns(model)) }
                catch { model.assistant.error = error.localizedDescription }
            }
    }

    @MainActor static func turns(_ model: DashboardModel) throws -> [AssistantTurn] {
        let registration = model.inference.activeID, memory = model.assistant.memory
        let available = model.contextLearningTargets(registration: registration)
        func target(_ id: String, _ title: String) -> MemoryInstructionTarget {
            available.first { $0.id == id } ?? .init(id: id, scope: id, title: title, text: "", revision: "preview")
        }
        var turns: [AssistantTurn] = []
        func exchange(_ human: String, _ reply: String, _ save: (String, String) throws -> AssistantLearnedRule) throws {
            let asked = AssistantTurn(role: "user", content: human, completed: true, created: Date.now.addingTimeInterval(Double(turns.count * 60 - 3600)))
            var answer = AssistantTurn(role: "assistant", content: reply, completed: true, created: asked.created?.addingTimeInterval(4))
            answer.learnedRules = [try save(human, asked.id.uuidString)]
            turns += [asked, answer]
        }
        let first = "Stop putting the fictional Riverside Students' Union newsletters in my Review inbox, unless they mention a deadline."
        var original: AssistantLearnedRule?
        try exchange(first, "Done. I'll keep those newsletters out of Review unless one mentions a deadline.") { human, turn in
            let receipt = try PAInstructionRules.add("Fictional Riverside Students' Union newsletters stay out of Review unless they mention a deadline.", targets: [target("review", "Review preferences")],
                                                     evidence: "Stop putting the fictional Riverside Students' Union newsletters in my Review inbox", certainty: .stated, human: human, memory: memory, registration: registration, turnID: turn)
            original = receipt; return receipt
        }
        try exchange("In my brief, always put coursework deadlines first, and keep that in mind when we chat too.", "Got it: coursework deadlines go first in your brief and in our chats.") { human, turn in
            try PAInstructionRules.add("Put coursework deadlines first.", targets: [target("brief", "Brief instructions"), target("assistant", "Assistant instructions")],
                                       evidence: "always put coursework deadlines first", certainty: .stated, human: human, memory: memory, registration: registration, turnID: turn)
        }
        try exchange("Actually, only hide those Students' Union newsletters at weekends.", "Changed: they stay out of Review at weekends only.") { human, turn in
            guard let id = original?.destinations.first?.memoryID, let issued = memory.records.first(where: { $0.id == id }) else { throw PAInstructionFailure("The fictional rule is unavailable.") }
            return try PAInstructionRules.replace(issued, title: "Review preferences", text: "Fictional Riverside Students' Union newsletters stay out of Review at weekends only, unless they mention a deadline.",
                                                  evidence: "only hide those Students' Union newsletters at weekends", certainty: .stated, human: human, memory: memory, registration: registration, turnID: turn)
        }
        return turns
    }
}
#endif
