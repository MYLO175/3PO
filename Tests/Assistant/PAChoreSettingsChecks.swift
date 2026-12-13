import Foundation

/// Fictional provider that records the model and effort each request carried.
@MainActor private final class ChoreBackend: PAInferenceConnection {
    var activeID: String
    var selectedModel: String
    var modelCatalogue: [String]
    let busy = false, usagePaused = false, inferenceVerified = true, hasSession = true
    private(set) var sent: [PAInferenceChoice] = []
    init(activeID: String, selectedModel: String, catalogue: [String]) { self.activeID = activeID; self.selectedModel = selectedModel; modelCatalogue = catalogue }
    func streamResponse(input: [[String: String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String {
        sent.append(.init(model: model ?? selectedModel, effort: effort)); return "{}"
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        sent.append(.init(model: model, effort: "none")); return .init(text: "", output: [], calls: [])
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        sent.append(.init(model: model, effort: effort)); return .init(text: "", output: [], calls: [])
    }
}

private var checks = 0, failures = 0
private func check(_ condition: Bool, _ name: String) {
    checks += 1
    if !condition { failures += 1; print("FAIL: " + name) }
}

@main struct ChoreChecks {
    @MainActor static func main() async throws {
        // Settings live at a path in this run's temporary folder: a bare suite name leaves a file in ~/Library/Preferences that removePersistentDomain empties but never deletes.
        let suite = FileManager.default.temporaryDirectory.appendingPathComponent("missioncontrol-chore-models-" + UUID().uuidString).path
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        // Purpose → group is total and matches the agreed table.
        let expected: [AIRequestPurpose: PAChoreGroup] = [
            .conversation: .chat, .setup: .chat,
            .emailReview: .email, .replyDraft: .email,
            .brief: .background, .suggestions: .background, .learning: .background, .organisation: .background,
            .placement: .background, .reviewFeedback: .background,
            .intentCheck: .plumbing, .mailSearch: .plumbing, .connectionCheck: .plumbing, .diagnostic: .plumbing,
        ]
        check(Set(expected.keys) == Set(AIRequestPurpose.allCases), "every purpose has an expected group")
        for purpose in AIRequestPurpose.allCases { check(purpose.choreGroup == expected[purpose], "group for " + purpose.rawValue) }
        check(PAChoreGroup.adjustable == [.chat, .email, .background], "plumbing is not adjustable")

        // Defaults: chat low, email medium, background high, plumbing medium; model is the main model.
        let chores = PAChoreSettings(defaults: defaults)
        check(chores.effort(.chat) == .low && chores.effort(.email) == .medium && chores.effort(.background) == .high && chores.effort(.plumbing) == .medium, "default efforts")
        for purpose in AIRequestPurpose.allCases {
            let choice = chores.choice(for: purpose, mainModel: "gpt-main", catalogue: ["gpt-main", "gpt-quick"])
            check(choice == .init(model: "gpt-main", effort: expected[purpose]!.defaultEffort.rawValue), "default choice for " + purpose.rawValue)
        }

        // Invalid or unowned changes are refused and leave saved values alone.
        check(!chores.setEffort("extreme", for: .chat) && chores.effort(.chat) == .low, "unknown effort refused")
        check(!chores.setEffort("High", for: .chat) && chores.effort(.chat) == .low, "effort is case-exact")
        check(!chores.setEffort("high", for: .plumbing) && chores.effort(.plumbing) == .medium, "plumbing stays medium")
        check(!chores.setEffort("high", for: .email) && defaults.object(forKey: PAChoreSettings.Keys.emailEffort) == nil, "email effort is changed only by the email service")
        check(!chores.setModel("claude-code:claude-haiku-5-5", for: .chat, provider: .chatGPT), "another provider's model refused")
        check(!chores.setModel("gpt-quick", for: .plumbing, provider: .chatGPT) && !chores.setModel("gpt-quick", for: .email, provider: .chatGPT), "plumbing and email models refused here")
        defaults.set("turbo", forKey: PAChoreSettings.Keys.effort(.background))
        check(chores.effort(.background) == .high, "a corrupt saved effort reads as the default")
        check(chores.setEffort("medium", for: .background) && chores.effort(.background) == .medium, "valid effort saved")
        check(chores.setEffort("high", for: .background), "background back to high")

        // Existing email checking values are read exactly and never rewritten.
        defaults.set("gpt-email", forKey: PAChoreSettings.Keys.emailModel)
        defaults.set("high", forKey: PAChoreSettings.Keys.emailEffort)
        check(chores.choice(for: .emailReview, mainModel: "gpt-main", catalogue: []) == .init(model: "gpt-email", effort: "high"), "email values used")
        check(chores.choice(for: .replyDraft, mainModel: "gpt-main", catalogue: []) == .init(model: "gpt-email", effort: "high"), "reply drafts use email values")
        check(chores.choice(for: .emailReview, mainModel: "claude-code:claude-opus-5-5", catalogue: []).model == "claude-code:claude-opus-5-5", "email model of another provider falls back")
        _ = chores.setEffort("low", for: .chat); _ = chores.setModel("gpt-quick", for: .chat, provider: .chatGPT); _ = chores.setModel("", for: .background, provider: .chatGPT)
        check(defaults.string(forKey: "emailSummaryModel") == "gpt-email" && defaults.string(forKey: "emailSummaryEffort") == "high", "email keys untouched by other changes")
        defaults.set("medium", forKey: PAChoreSettings.Keys.emailEffort)
        defaults.removeObject(forKey: PAChoreSettings.Keys.emailModel)

        // Catalogue: a saved model outside the provider's list falls back without being erased; an unknown list trusts it.
        check(chores.choice(for: .conversation, mainModel: "gpt-main", catalogue: ["gpt-main", "gpt-quick"]) == .init(model: "gpt-quick", effort: "low"), "chat model used")
        check(chores.choice(for: .conversation, mainModel: "gpt-main", catalogue: ["gpt-main"]).model == "gpt-main", "model missing from catalogue falls back")
        check(chores.choice(for: .conversation, mainModel: "gpt-main", catalogue: []).model == "gpt-quick", "unknown catalogue trusts the saved choice")
        check(chores.model(.chat, provider: .chatGPT) == "gpt-quick", "fallback keeps the saved choice")
        check(chores.choice(for: .intentCheck, mainModel: "gpt-main", catalogue: ["gpt-main", "gpt-quick"]) == .init(model: "gpt-main", effort: "medium"), "safety checks keep the main model at medium")

        // Router: one provider switch covers all work, and each provider keeps its own saved choice.
        let claudeMain = "claude-code:claude-sonnet-5-5", claudeQuick = "claude-code:claude-haiku-5-5"
        let chatGPT = ChoreBackend(activeID: "fictional-account", selectedModel: "gpt-main", catalogue: ["gpt-main", "gpt-quick"])
        let claude = ChoreBackend(activeID: "", selectedModel: claudeMain, catalogue: [claudeMain, claudeQuick])
        let router = PAInferenceRouter(chatGPT: chatGPT, claude: claude, defaults: defaults)
        check(router.choice(for: .conversation) == .init(model: "gpt-quick", effort: "low"), "router uses chat setting")
        try router.select(.claudeCode)
        check(router.choice(for: .conversation) == .init(model: claudeMain, effort: "low"), "after a switch the ChatGPT pick falls back to the Claude main model")
        check(router.chores.setModel(claudeQuick, for: .chat, provider: .claudeCode), "Claude chat pick saved")
        check(router.choice(for: .conversation).model == claudeQuick && router.choice(for: .brief) == .init(model: claudeMain, effort: "high"), "Claude picks apply")
        check(router.choice(for: .conversation, main: "gpt-main").model == "gpt-quick", "a job captured under ChatGPT keeps its provider")
        check(router.foreground.choice(for: .setup).model == claudeQuick, "foreground router forwards the choice")
        try router.select(.chatGPT)
        check(router.choice(for: .conversation).model == "gpt-quick" && router.chores.model(.chat, provider: .claudeCode) == claudeQuick, "switching back restores the ChatGPT pick and keeps the Claude one")
        check(router.modelCatalogue == ["gpt-main", "gpt-quick"], "router reports the selected provider's catalogue")

        // Capture at job start: a later setting change applies only to later work.
        let captured = router.choice(for: .learning)
        _ = router.chores.setEffort("low", for: .background); _ = router.chores.setModel("gpt-quick", for: .background, provider: .chatGPT)
        _ = try await router.typedResult(input: [], instructions: "", tools: [], model: captured.model, effort: captured.effort, purpose: .learning)
        check(chatGPT.sent.last == .init(model: "gpt-main", effort: "high"), "captured job sends its captured model and effort")
        let later = router.choice(for: .learning)
        _ = try await router.foreground.toolResponse(input: [], instructions: "", tools: [], model: later.model, effort: later.effort, purpose: .learning) { _ in }
        check(chatGPT.sent.last == .init(model: "gpt-quick", effort: "low"), "later work uses the new setting")

        // Connections without per-chore settings keep their main model at medium.
        let plain = ChoreBackend(activeID: "a", selectedModel: "gpt-plain", catalogue: [])
        check(plain.choice(for: .conversation) == .init(model: "gpt-plain", effort: "medium") && plain.choice(for: .brief, main: "gpt-x").model == "gpt-x", "protocol default")

        // Usage records: effort is optional and older records still decode.
        var record = AIUsageRecord(registration: "fictional", model: "gpt-main", purpose: .brief, started: Date(timeIntervalSince1970: 1_800_000_000))
        record.effort = "high"
        let encoded = try JSONEncoder().encode(record)
        check(try JSONDecoder().decode(AIUsageRecord.self, from: encoded).effort == "high", "effort round-trips")
        var legacy = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        legacy.removeValue(forKey: "effort")
        let old = try JSONDecoder().decode(AIUsageRecord.self, from: JSONSerialization.data(withJSONObject: legacy))
        check(old.effort == nil && AIUsageRules.valid(old) && AIUsageRules.valid(record), "older record without effort stays valid")
        check(AIUsageRules.efforts == Set(PAReasoningEffort.allCases.map(\.rawValue)), "usage levels match the reasoning levels")

        print("\(checks - failures)/\(checks) chore-model checks passed")
        if failures > 0 { exit(1) }
    }
}
