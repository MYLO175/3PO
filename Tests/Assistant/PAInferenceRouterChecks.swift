import Foundation

@MainActor private final class FictionalBackend: PAInferenceConnection {
    var activeID: String
    var selectedModel: String
    var busy = false, usagePaused = false, inferenceVerified = true, hasSession = true
    let overridesTypedResult: Bool
    private(set) var calls: [(kind: String, model: String?, effort: String?)] = []
    init(activeID: String, selectedModel: String, overridesTypedResult: Bool = false) {
        self.activeID = activeID; self.selectedModel = selectedModel; self.overridesTypedResult = overridesTypedResult
    }
    func streamResponse(input: [[String: String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String {
        calls.append(("stream", model, effort)); return "{}"
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        calls.append(("tool", model, nil)); return .init(text: "", output: [], calls: [])
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        calls.append(("tool", model, effort)); return .init(text: "", output: [], calls: [])
    }
    func typedResult(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose) async throws -> PAResponse {
        guard overridesTypedResult else {
            return try await toolResponse(input: input, instructions: instructions, tools: tools, model: model, effort: effort, purpose: purpose) { _ in }
        }
        calls.append(("typed", model, effort)); return .init(text: "", output: [], calls: [])
    }
}

/// A backend relying on the protocol's default typedResult.
@MainActor private final class DefaultTypedBackend: PAInferenceConnection {
    let activeID = "fictional-account", selectedModel = "fictional-gpt"
    let busy = false, usagePaused = false, inferenceVerified = true, hasSession = true
    private(set) var toolEfforts: [String] = []
    func streamResponse(input: [[String: String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String { "" }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        toolEfforts.append("none"); return .init(text: "", output: [], calls: [])
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        toolEfforts.append(effort); return .init(text: "", output: [], calls: [])
    }
}

/// A provider with the same two lanes as the real connections. Requests stay in flight until released.
@MainActor private final class LaneBackend: PAInferenceConnection {
    let activeID = "fictional-account", selectedModel = "fictional-gpt"
    var usagePaused = false, inferenceVerified = true, hasSession = true
    private var lanes = PAInferenceLaneState()
    var busy: Bool { lanes.busy }
    var foregroundBusy: Bool { lanes.foreground }
    var backgroundBusy: Bool { lanes.background }
    var release: Set<String> = []
    var failUsage: Set<String> = []
    private(set) var log: [String] = []
    private func run(_ name: String, _ onDelta: (String) -> Void) async throws -> String {
        let lane = PAInferenceLane.current
        guard !usagePaused, lanes.claim(lane) else { log.append("refused " + name); throw CancellationError() }
        defer { lanes.release(lane) }
        log.append("start " + name)
        onDelta("partial ")
        while !release.contains(name) {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { log.append("cancelled " + name); throw error }
        }
        if failUsage.contains(name) { usagePaused = true; log.append("usage " + name); throw PAInferenceRouteError.accountMismatch }
        onDelta("done"); log.append("end " + name)
        return name
    }
    func streamResponse(input: [[String: String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String {
        try await run(instructions, onDelta)
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        .init(text: try await run(instructions, onDelta), output: [], calls: [])
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        .init(text: try await run(instructions, onDelta), output: [], calls: [])
    }
}

@MainActor private func laneChecks(defaults: UserDefaults) async throws {
    func settle() async { for _ in 0..<6 { try? await Task.sleep(for: .milliseconds(10)) } }
    var state = PAInferenceLaneState()
    assert(state.claim(.background) && !state.claim(.background) && state.claim(.foreground) && !state.claim(nil))
    state.release(.foreground); assert(state.background && !state.foreground && !state.claim(nil), "account work needs both lanes")
    state.release(.background); assert(state.claim(nil) && !state.claim(.foreground) && !state.claim(.background))
    state.release(nil); assert(!state.busy)

    let backend = LaneBackend()
    let router = PAInferenceRouter(chatGPT: backend, defaults: defaults)
    var turnActive = false
    router.foregroundTurnActive = { turnActive }
    func background(_ name: String) -> Task<String?, Never> { Task { try? await router.streamResponse(input: [], instructions: name, model: nil, effort: "low", purpose: .brief) { _ in } } }
    var deltas = ""
    func foreground(_ name: String) -> Task<String?, Never> { Task { try? await router.foreground.toolResponse(input: [], instructions: name, tools: [], model: "fictional-gpt", purpose: .conversation) { deltas += $0 }.text } }

    // A held background request; a foreground request starts, streams and completes beside it.
    let brief = background("brief"); await settle()
    assert(router.busy && router.backgroundBusy && !router.foregroundBusy && !router.foreground.busy, "background work leaves the foreground lane free")
    turnActive = true
    let chat = foreground("chat"); await settle()
    assert(router.foregroundBusy && router.foreground.busy && deltas == "partial ", "the foreground request streams while the background one is held")
    backend.release.insert("chat")
    let chatReply = await chat.value
    assert(chatReply == "chat" && deltas == "partial done" && router.backgroundBusy && !router.foregroundBusy)

    // Two background requests still do not overlap, and neither do two foreground ones.
    let second = await background("second").value
    assert(second == nil && backend.log.contains("refused second"))
    let held = foreground("held"); await settle()
    let extra = await foreground("extra").value
    assert(extra == nil && backend.log.contains("refused extra"))

    // Stop on the foreground request leaves the background request running.
    held.cancel()
    let stopped = await held.value
    assert(stopped == nil && backend.log.contains("cancelled held") && router.backgroundBusy && !backend.log.contains("cancelled brief"))

    // The finished background result is handed back only after the foreground turn ends.
    backend.release.insert("brief"); await settle()
    assert(backend.log.contains("end brief") && !backend.backgroundBusy && router.busy && router.backgroundBusy, "a finished result held for the turn still counts as background work")
    turnActive = false
    let briefReply = await brief.value
    assert(briefReply == "brief" && !router.busy)

    // A background request made while a turn is already running is never held.
    turnActive = true; backend.release.insert("inside")
    let inside = await background("inside").value
    assert(inside == "inside"); turnActive = false

    // A usage-limit failure in the background pauses both lanes.
    let failing = background("failing"); await settle()
    let waiting = foreground("waiting"); await settle()
    backend.failUsage.insert("failing"); backend.release.insert("failing"); await settle()
    assert(router.usagePaused && router.foreground.usagePaused, "the pause is shared")
    backend.release.insert("waiting")
    _ = await failing.value; _ = await waiting.value
    let afterBackground = await background("after-background").value, afterForeground = await foreground("after-foreground").value
    assert(afterBackground == nil && afterForeground == nil && backend.log.contains("refused after-background") && backend.log.contains("refused after-foreground"))
    print("Inference lane checks passed")
}

@main struct Checks {
    @MainActor static func main() async throws {
        // Settings live at a path in this run's temporary folder: a bare suite name leaves a file in ~/Library/Preferences that removePersistentDomain empties but never deletes.
        let suite = FileManager.default.temporaryDirectory.appendingPathComponent("missioncontrol-router-checks-" + UUID().uuidString).path
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let claudeModel = PAProvider.claudeModelTag + "claude-sonnet-5-5"

        assert(PAProvider(model: claudeModel) == .claudeCode)
        assert(PAProvider(model: "gpt-6.1-sol") == .chatGPT)
        assert(PAProvider(model: "claude-sonnet-5-5") == .chatGPT, "only the explicit tag routes to Claude")

        // Without a Claude backend, behaviour is exactly the ChatGPT connection's.
        let chatGPT = FictionalBackend(activeID: "fictional-account", selectedModel: "fictional-gpt")
        defaults.set(PAProvider.claudeCode.rawValue, forKey: PAInferenceRouter.Keys.provider)
        let plain = PAInferenceRouter(chatGPT: chatGPT, defaults: defaults)
        assert(plain.provider == .chatGPT, "a stored Claude choice is ignored when no Claude backend exists")
        assert(plain.activeID == "fictional-account" && plain.selectedModel == "fictional-gpt")
        do { try plain.select(.claudeCode); assertionFailure("Claude must be unavailable") }
        catch let error as PAInferenceRouteError { assert(error == .providerUnavailable(.claudeCode)) }
        do { _ = try await plain.toolResponse(input: [], instructions: "", tools: [], model: claudeModel, purpose: .conversation) { _ in }; assertionFailure("Claude model must not reach ChatGPT") }
        catch let error as PAInferenceRouteError { assert(error == .providerUnavailable(.claudeCode)) }
        assert(chatGPT.calls.isEmpty)
        defaults.removeObject(forKey: PAInferenceRouter.Keys.provider)

        // Effort is forwarded rather than dropped; nil model means the current selection.
        _ = try await plain.toolResponse(input: [], instructions: "", tools: [], model: "fictional-gpt", effort: "high", purpose: .conversation) { _ in }
        _ = try await plain.streamResponse(input: [], instructions: "", model: nil, effort: "low", purpose: .intentCheck) { _ in }
        assert(chatGPT.calls.map(\.kind) == ["tool", "stream"] && chatGPT.calls[0].effort == "high" && chatGPT.calls[1].effort == "low")

        // Selecting Claude keeps the workspace registration and persists the choice.
        let claude = FictionalBackend(activeID: "", selectedModel: claudeModel, overridesTypedResult: true)
        let router = PAInferenceRouter(chatGPT: chatGPT, claude: claude, defaults: defaults)
        assert(router.provider == .chatGPT && router.activeID == "fictional-account")
        try router.select(.claudeCode)
        assert(router.provider == .claudeCode && router.activeID == "fictional-account" && router.pinnedRegistration == "fictional-account")
        assert(router.selectedModel == claudeModel)
        let reopened = PAInferenceRouter(chatGPT: chatGPT, claude: claude, defaults: defaults)
        assert(reopened.provider == .claudeCode && reopened.activeID == "fictional-account", "the choice survives reopening")

        // Captured models keep their provider; typed results reach a provider's own implementation.
        _ = try await router.toolResponse(input: [], instructions: "", tools: [], model: "fictional-gpt", purpose: .conversation) { _ in }
        _ = try await router.typedResult(input: [], instructions: "", tools: [], model: claudeModel, effort: "medium", purpose: .brief)
        _ = try await router.streamResponse(input: [], instructions: "", model: nil, effort: "medium", purpose: .intentCheck) { _ in }
        assert(chatGPT.calls.count == 3 && chatGPT.calls[2].model == "fictional-gpt")
        assert(claude.calls.map(\.kind) == ["typed", "stream"])

        // State follows the selected provider; busy covers both backends.
        claude.usagePaused = true
        assert(router.usagePaused && !plain.usagePaused)
        claude.usagePaused = false
        chatGPT.busy = true; assert(router.busy); chatGPT.busy = false
        claude.busy = true; assert(router.busy && !plain.busy); claude.busy = false

        // ChatGPT may not finish captured work under a different account while Claude owns the workspace.
        chatGPT.activeID = "other-fictional-account"
        assert(router.activeID == "fictional-account")
        do { _ = try await router.toolResponse(input: [], instructions: "", tools: [], model: "fictional-gpt", purpose: .conversation) { _ in }; assertionFailure("account mismatch must refuse") }
        catch let error as PAInferenceRouteError { assert(error == .accountMismatch) }
        assert(chatGPT.calls.count == 3, "no request reached ChatGPT")
        try router.select(.chatGPT)
        assert(router.activeID == "other-fictional-account", "switching back follows ChatGPT's account, as today")

        // A Claude-only workspace receives one stable local registration.
        let fresh = FictionalBackend(activeID: "", selectedModel: "fictional-gpt")
        let isolated = UserDefaults(suiteName: suite + "-fresh")!
        defer { isolated.removePersistentDomain(forName: suite + "-fresh") }
        let local = PAInferenceRouter(chatGPT: fresh, claude: claude, defaults: isolated)
        try local.select(.claudeCode)
        let pinned = local.activeID
        assert(pinned.hasPrefix("local-") && pinned.count > 20)
        try local.select(.chatGPT); try local.select(.claudeCode)
        assert(local.activeID == pinned)

        // The protocol default sends a typed result as one effort-carrying tool request.
        let defaulted = DefaultTypedBackend()
        _ = try await defaulted.typedResult(input: [], instructions: "", tools: [], model: "fictional-gpt", effort: "medium", purpose: .learning)
        assert(defaulted.toolEfforts == ["medium"])
        try await laneChecks(defaults: defaults)
        print("PAInferenceRouter checks passed")
    }
}
