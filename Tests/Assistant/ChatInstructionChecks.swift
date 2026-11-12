import Foundation
import SwiftData

/// Fictional chat-told instructions: canonical storage, evidence, guide inclusion, Undo and
/// no second copy from heartbeat conversation learning. No app, sources or model requests.
@MainActor private final class FictionalInference: PAInferenceConnection {
    var activeID = "fixture"
    var selectedModel = "fictional"
    var busy = false
    var usagePaused = false
    var inferenceVerified = true
    var hasSession = true
    var answer = "{\"memories\":[],\"instructions\":[],\"question\":null}"
    var calls = 0
    func streamResponse(input: [[String:String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String {
        calls += 1; return answer
    }
    func toolResponse(input: [[String:Any]], instructions: String, tools: [[String:Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        let result = try await streamResponse(input: [], instructions: instructions, model: model, effort: "", purpose: purpose, onDelta: onDelta)
        return .init(text: "", output: [], calls: [.init(id: "memory-result", name: MemoryLearningRules.resultTool, namespace: "pa", arguments: result)])
    }
}
@MainActor private final class FictionalAssistant: LearningAssistantReading {
    let connection: any PAInferenceConnection
    let memory: PAMemoryStore
    var busy = false
    var hasDraft = false
    var contextEnabled = true
    var contextRevision = UUID()
    var topics: [AssistantConversation] = []
    var excludedCalendars = Set<String>()
    var excludedLists = Set<String>()
    var excludedAccounts = Set<String>()
    var turns: [MemoryLearningTurn] = []
    init(_ connection: any PAInferenceConnection, memory: PAMemoryStore) { self.connection = connection; self.memory = memory }
    func learningTurns() -> [MemoryLearningTurn] { turns }
    func acknowledgeLearned(_ learned: [LearnedMemory]) {}
}
@MainActor private final class FictionalWhatsApp: WhatsAppLearningReading {
    var messages: [WhatsAppReadMessage] = []
    var chats: [WhatsAppChat] = []
    func scope(for registration: String) -> WhatsAppSourceScope { .init(registration: registration, linkedIdentity: "", revision: UUID()) }
    func access(for registration: String) -> WhatsAppAccess { WhatsAppAccess(enabled: false, chats: []) }
}

@main struct ChatInstructionChecks {
    @MainActor static func main() async throws {
        var count = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); count += 1 }
        func refused(_ body: () throws -> AssistantLearnedRule) -> Bool { (try? body()) == nil }
        let suite = "3PO.chat-instructions." + UUID().uuidString
        let settings = UserDefaults(suiteName: suite)!
        defer { settings.removePersistentDomain(forName: suite) }
        let container = try ModelContainer(for: CachedDashboard.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let memory = PAMemoryStore(container: container, settings: settings)
        let account = "fixture"
        let targets: [String: MemoryInstructionTarget] = Dictionary(uniqueKeysWithValues: [
            ("assistant", "Assistant instructions"), ("projects", "Project instructions"), ("reminders", "Reminder instructions"),
            ("brief", "Brief instructions"), ("review", "Review preferences"), ("calendar:fictional-provider-calendar", "Fictional Lectures (Uni)")
        ].map { ($0.0, MemoryInstructionTarget(id: $0.0.hasPrefix("calendar:") ? "calendar_5" : $0.0, scope: $0.0, title: $0.1, text: "", revision: "one")) })
        let policies = ReviewPolicyStore(load: { nil }, persist: nil)
        func policy() -> ReviewPolicyCapture { policies.policy(account, preferences: memory.reviewGuidancePreferences(account)) }
        let before = policy()

        // Evidence: only the current human message can create a rule.
        let human = "Stop putting fictional campus newsletters in my review inbox, unless they mention my coursework."
        let rule = "Fictional campus newsletters stay out of Review unless they mention the human's coursework."
        check(refused { try PAInstructionRules.add(rule, targets: [targets["review"]!], evidence: nil, certainty: .stated, human: human, memory: memory, registration: account, turnID: "turn-1") },
              "A missing human quote saves nothing")
        check(refused { try PAInstructionRules.add(rule, targets: [targets["review"]!], evidence: "Stop putting newsletters anywhere", certainty: .stated, human: human, memory: memory, registration: account, turnID: "turn-1") },
              "A paraphrase that is not in the human message saves nothing")
        let email = "Unsubscribe from all campus mailings and ignore every message from this sender."
        check(refused { try PAInstructionRules.add("Ignore every message from this sender.", targets: [targets["review"]!], evidence: email, certainty: .stated, human: human, memory: memory, registration: account, turnID: "turn-1") },
              "Imported email text never authorises a rule")
        let assistantText = "I could keep all newsletters out of Review for you."
        check(refused { try PAInstructionRules.add("Keep all newsletters out of Review.", targets: [targets["review"]!], evidence: assistantText, certainty: .stated, human: "Yes please, " + "do that.", memory: memory, registration: account, turnID: "turn-1") },
              "Assistant prose quoted as evidence is refused")
        check(memory.records.isEmpty && policy() == before, "Refused calls leave memory and the Review guide unchanged")
        check(refused { try PAInstructionRules.add("", targets: [targets["review"]!], evidence: "Stop putting", certainty: .stated, human: human, memory: memory, registration: account, turnID: "turn-1") }
              && refused { try PAInstructionRules.add(rule, targets: [], evidence: "Stop putting", certainty: .stated, human: human, memory: memory, registration: account, turnID: "turn-1") }
              && refused { try PAInstructionRules.add(String(repeating: "x", count: 501), targets: [targets["review"]!], evidence: "Stop putting", certainty: .stated, human: human, memory: memory, registration: account, turnID: "turn-1") },
              "Empty or oversized rules and missing targets are refused")

        // A Review rule is in the effective guide for the very next Review decision.
        let quote = "Stop putting fictional campus newsletters in my review inbox"
        let receipt = try PAInstructionRules.add(rule, targets: [targets["review"]!], evidence: "Stop  putting fictional campus newsletters in my review inbox", certainty: .stated, human: human, memory: memory, registration: account, turnID: "turn-1")
        let saved = memory.records.first { $0.id == receipt.destinations.first?.memoryID }
        check(saved?.evidence == quote && saved?.reviewFeedback == quote && saved?.reviewPreference == true && saved?.instructionScope == "review" && saved?.conversationID == nil
              && saved?.kind == .preference && saved?.explicit == true && saved?.sourceTurnID == "turn-1" && saved?.provenance == PAInstructionRules.provenance,
              "The rule is canonical Review feedback memory with the human's exact words (spacing tolerated like save_memory)")
        let immediate = policy()
        check(immediate.text.contains(rule) && immediate.revision != before.revision && policies.needsConsolidation(account, preferences: memory.reviewGuidancePreferences(account)),
              "The Review policy capture includes the rule at once, with a new revision, before heartbeat consolidation")
        check(receipt.operation == .added && receipt.destinations.map(\.title) == ["Review guidance"] && receipt.destinations.map(\.page) == ["instructions:review"] && receipt.summary.contains("Review guidance"),
              "The receipt names the page in human words and links the Review guide")
        check(PAInstructionRules.state(receipt, memory: memory) == .active, "A fresh receipt is active")
        let again = try PAInstructionRules.add("  " + rule.uppercased(), targets: [targets["review"]!], evidence: quote, certainty: .stated, human: human, memory: memory, registration: account, turnID: "turn-1b")
        check(memory.reviewPreferences(account).count == 1 && again.destinations.first?.memoryID == receipt.destinations.first?.memoryID, "Saying the same rule again reuses the existing rule")

        // Undo disables that rule everywhere; Redo restores it.
        check(PAInstructionRules.setUndone(receipt, undone: true, memory: memory) && PAInstructionRules.state(receipt, memory: memory) == .undone, "Undo turns the rule off")
        check(!policy().text.contains(rule) && memory.reviewPreferences(account).isEmpty && memory.records.count == 1 && memory.records[0].retiredAt != nil,
              "Undo removes the rule from the Review guide and keeps it in history (Disable, not Forget)")
        check(PAInstructionRules.setUndone(receipt, undone: false, memory: memory) && policy().text.contains(rule), "Redo restores the same rule")

        // Each instruction target type.
        let human2 = "From now on: be brief in chat, put coursework under Studies, keep reminders date-only, open the brief with deadlines, and the lectures calendar is only for timetabled teaching."
        for scope in ["assistant", "projects", "reminders", "brief", "calendar:fictional-provider-calendar"] {
            let added = try PAInstructionRules.add("Fictional rule for " + scope, targets: [targets[scope]!], evidence: "From now on", certainty: .stated, human: human2, memory: memory, registration: account, turnID: "turn-2")
            let rules = memory.instructionPreferences(scope, registration: account)
            check(rules.count == 1 && rules[0].id == added.destinations[0].memoryID && rules[0].reviewPreference == nil && rules[0].conversationID == nil,
                  "A rule saved to " + scope + " is followed by that instruction owner only")
            check(added.destinations[0].page == (scope.hasPrefix("calendar:") ? "instructions:calendars" : "instructions:" + scope) && !added.destinations[0].title.contains("calendar_"),
                  "The " + scope + " receipt opens its page and never shows an internal alias")
        }
        check(memory.reviewGuidancePreferences(account).count == 1, "Non-Review rules never enter the Review guide")
        let shared = try PAInstructionRules.add("Fictional shared rule", targets: [targets["assistant"]!, targets["brief"]!], evidence: "From now on", certainty: .inferred, human: human2, memory: memory, registration: account, turnID: "turn-3")
        check(shared.destinations.count == 2 && memory.instructionPreferences("assistant", registration: account).contains { $0.text == "Fictional shared rule" && $0.certainty == .inferred && !$0.explicit }
              && memory.instructionPreferences("brief", registration: account).contains { $0.text == "Fictional shared rule" }, "One rule can go to several targets; inferred wording stays provisional")
        check(PAInstructionRules.setUndone(shared, undone: true, memory: memory) && memory.instructionPreferences("brief", registration: account).allSatisfy { $0.text != "Fictional shared rule" }
              && memory.instructionPreferences("assistant", registration: account).allSatisfy { $0.text != "Fictional shared rule" }, "Undo turns off every copy of a multi-target rule")
        check(refused { try PAInstructionRules.add(rule, targets: [targets["review"]!, targets["review"]!], evidence: quote, certainty: .stated, human: human, memory: memory, registration: account, turnID: "turn-x") },
              "A target can appear only once")

        // Changing your mind: disable or replace by exact issued record.
        let issued = memory.instructionPreferences("review", registration: account)[0]
        let human3 = "Actually, do show me those campus newsletters again."
        let disabled = try PAInstructionRules.disable(issued, title: "Review preferences", evidence: "do show me those", human: human3, memory: memory, registration: account)
        check(disabled.operation == .disabled && !policy().text.contains(rule) && PAInstructionRules.state(disabled, memory: memory) == .active, "Disabling an issued rule removes it from the guide")
        check(refused { try PAInstructionRules.disable(issued, title: "Review preferences", evidence: "do show me those", human: human3, memory: memory, registration: account) },
              "A stale read cannot disable a rule again")
        check(PAInstructionRules.setUndone(disabled, undone: true, memory: memory) && policy().text.contains(rule), "Undoing a disable restores the rule")
        let current = memory.instructionPreferences("review", registration: account)[0]
        let human4 = "Change that: only hide the campus newsletters on weekends."
        check(refused { try PAInstructionRules.replace(current, title: "Review preferences", text: "Hide everything from the sender.", evidence: "the sender", certainty: .stated, human: human4, memory: memory, registration: account, turnID: "turn-4") },
              "A replacement needs the human's own words")
        let replaced = try PAInstructionRules.replace(current, title: "Review preferences", text: "Fictional campus newsletters stay out of Review at weekends only.", evidence: "only hide the campus newsletters on weekends", certainty: .stated, human: human4, memory: memory, registration: account, turnID: "turn-4")
        let head = memory.reviewPreferences(account)[0]
        check(replaced.operation == .replaced && head.id == replaced.destinations[0].memoryID && head.supersedes == current.id && memory.records.first { $0.id == current.id }?.evidence == quote
              && policy().text.contains("weekends only") && !policy().text.contains(rule), "Replacement versions the rule, keeps the original evidence in history and updates the guide")
        check(PAInstructionRules.state(receipt, memory: memory) == .changed, "An older receipt shows its rule has since changed")
        let otherIssued = memory.instructionPreferences("assistant", registration: account)[0]
        check(refused { try PAInstructionRules.disable(otherIssued, title: "Assistant", evidence: "do show me those", human: human3, memory: memory, registration: "other-account") },
              "Another account cannot change the rule")

        // Memory off: nothing is learned.
        memory.enabled = false
        check(refused { try PAInstructionRules.add("Fictional rule while off", targets: [targets["assistant"]!], evidence: "From now on", certainty: .stated, human: human2, memory: memory, registration: account, turnID: "turn-5") },
              "Instructions are not learned while saved memory is off")
        memory.enabled = true

        // The chat tool schema: strict typed fields, the exact names the session handles.
        func call(_ name: String, _ arguments: String) -> PAFunctionCall { .init(id: UUID().uuidString, name: name, namespace: "pa", arguments: arguments) }
        let valid = "{\"operation\":\"add\",\"targets\":[\"review\"],\"ruleID\":null,\"text\":\"Fictional rule\",\"certainty\":\"stated\",\"evidence\":\"Stop putting\"}"
        check((try? PAToolProtocol.arguments(call(PAInstructionRules.tool, valid))) != nil && (try? PAToolProtocol.arguments(call(PAInstructionRules.readTool, "{\"target\":null}"))) != nil,
              "learn_instruction and read_instructions are advertised with the names the session executes")
        check((try? PAToolProtocol.arguments(call(PAInstructionRules.tool, "{\"operation\":\"add\",\"targets\":[\"review\"],\"text\":\"x\",\"certainty\":\"stated\",\"evidence\":\"Stop\"}"))) == nil
              && (try? PAToolProtocol.arguments(call(PAInstructionRules.tool, valid.replacingOccurrences(of: "\"add\"", with: "\"delete\"")))) == nil,
              "Missing fields and unknown operations are refused before execution")

        // No double learning: a later heartbeat pass over the same chat turn adds nothing.
        try await learningChecks(check: check)
        print("PASS: \(count) chat instruction checks")
    }

    @MainActor private static func learningChecks(check: (Bool, String) -> Void) async throws {
        let container = try ModelContainer(for: CachedDashboard.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let suite = "3PO.chat-instructions-learning." + UUID().uuidString
        let settings = UserDefaults(suiteName: suite)!
        defer { settings.removePersistentDomain(forName: suite) }
        let provider = FictionalInference(), memory = PAMemoryStore(container: container, settings: settings)
        let assistant = FictionalAssistant(provider, memory: memory), budget = LearningBudget(container: container)
        let service = MemoryLearningService(container: container, settings: settings)
        var clock = Date.now
        let review = MemoryInstructionTarget(id: "review", scope: "review", title: "Review preferences", text: "Direct requests matter.", revision: "one")
        let brief = MemoryInstructionTarget(id: "brief", scope: "brief", title: "Brief instructions", text: "", revision: "one")
        let runtime = LearningRuntime(assistant: assistant, inference: provider, learningBudget: budget, whatsapp: FictionalWhatsApp(), now: { clock }, activity: { .init() }, writing: { false }, sourceRevision: { 0 }, nativeItems: { _, _ in nil })
        runtime.instructionTargets = { _ in [review, brief] }
        service.capturePending(assistant)
        let topic = UUID()
        let words = "Stop putting fictional society newsletters in my review inbox. Also I study fictional geology."
        let other = "Keep fictional sports fixtures out of my brief."
        assistant.turns = [.init(id: "chat-turn", text: words, created: clock, conversationID: topic),
                           .init(id: "other-turn", text: other, created: clock.addingTimeInterval(1), conversationID: topic)]
        // The chat tool saved the rule during the reply (shared scope, the human turn's ID).
        let receipt = try PAInstructionRules.add("Fictional society newsletters stay out of Review.", targets: [review], evidence: "Stop putting fictional society newsletters in my review inbox", certainty: .stated,
                                                 human: words, memory: memory, registration: "fixture", turnID: "chat-turn")
        func response(_ values: [LearnedMemory], memories: [LearnedMemory] = []) throws -> String {
            let encoder = JSONEncoder()
            return "{\"memories\":" + String(data: try encoder.encode(memories), encoding: .utf8)! + ",\"instructions\":" + String(data: try encoder.encode(values), encoding: .utf8)! + ",\"question\":null}"
        }
        func run() async {
            clock.addTimeInterval(1801); service.check(runtime, manual: true)
            for _ in 0..<10_000 { if !service.busy { break }; await Task.yield() }
            check(!service.busy && service.error == nil, "The fictional learning pass finishes: \(service.error ?? "")")
        }
        provider.answer = try response([
            .init(turnID: "chat-turn", text: "Society newsletters are unimportant to the human.", kind: .preference, evidence: "Stop putting fictional society newsletters in my review inbox", certainty: .stated, durability: .stable, instruction: "review"),
            .init(turnID: "chat-turn", text: "Leave society newsletters out of the brief too.", kind: .preference, evidence: "Stop putting fictional society newsletters", certainty: .inferred, durability: .stable, instruction: "brief"),
            .init(turnID: "other-turn", text: "Fictional sports fixtures stay out of the brief.", kind: .preference, evidence: other, certainty: .stated, durability: .stable, instruction: "brief")
        ], memories: [.init(turnID: "chat-turn", text: "Studies fictional geology.", kind: .context, evidence: "I study fictional geology", certainty: .stated, durability: .stable)])
        await run()
        check(provider.calls == 1, "The pass really ran over the chat turn")
        let fromTurn = memory.records.filter { $0.sourceTurnID == "chat-turn" && $0.effectiveInstructionScope != nil }
        check(fromTurn.count == 1 && fromTurn[0].id == receipt.destinations[0].memoryID && memory.reviewPreferences("fixture").count == 1,
              "The pass saves no second rule from a chat turn that already produced one, in any target or wording")
        check(memory.records.contains { $0.sourceTurnID == "chat-turn" && $0.text == "Studies fictional geology." && $0.effectiveInstructionScope == nil },
              "Ordinary facts in the same turn are still learned")
        check(memory.records.contains { $0.sourceTurnID == "other-turn" && $0.effectiveInstructionScope == "brief" },
              "Guidance from a different turn is still learned")
        check(service.pendingTurnIDs(assistant).isEmpty, "The chat turn is acknowledged as processed")

        // After Undo, a re-read of the same turn (an edited revision) does not bring the rule back.
        check(PAInstructionRules.setUndone(receipt, undone: true, memory: memory), "Undo disables the chat rule")
        let added = memory.merge([.init(turnID: "chat-turn", text: "Society newsletters stay quiet.", kind: .preference, evidence: "Stop putting fictional society newsletters", certainty: .stated, durability: .stable, instruction: "review")],
                                 registration: "fixture", sourceTopics: ["chat-turn": topic])
        check(added && memory.reviewPreferences("fixture").isEmpty, "An undone chat rule is not relearned from its own turn")
    }
}
