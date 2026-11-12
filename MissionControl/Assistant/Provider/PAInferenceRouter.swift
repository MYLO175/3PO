import Foundation
import Observation

/// The transport serving a request. Captured model strings carry it,
/// so a job keeps the provider it started with after the human switches.
enum PAProvider: String, CaseIterable, Sendable {
    case chatGPT = "chatgpt"
    case claudeCode = "claude-code"
    /// Anthropic's API with the person's own key, paid from their Console credits (12 November).
    case claudeAPI = "claude-api"
    static let claudeModelTag = "claude-code:"
    static let claudeAPIModelTag = "claude-api:"
    init(model: String) { self = model.hasPrefix(Self.claudeModelTag) ? .claudeCode : model.hasPrefix(Self.claudeAPIModelTag) ? .claudeAPI : .chatGPT }
    var displayName: String { switch self { case .chatGPT: "ChatGPT"; case .claudeCode: "Claude"; case .claudeAPI: "Claude API" } }
    /// Both Claude routes send context to Anthropic and run under the pinned workspace registration.
    var usesAnthropic: Bool { self != .chatGPT }
}

enum PAInferenceRouteError: LocalizedError, Equatable {
    case providerUnavailable(PAProvider)
    case accountMismatch
    var errorDescription: String? {
        switch self {
        case .providerUnavailable(let provider): "\(provider.displayName) is not available in this build; no request was sent."
        case .accountMismatch: "The selected ChatGPT account differs from the workspace Claude is using; no request was sent."
        }
    }
}

/// Routes each request to the provider of its captured model while reporting one
/// workspace registration. That registration is the data-partition key, so a
/// provider switch never hides or re-partitions saved records.
@MainActor @Observable final class PAInferenceRouter: PAInferenceConnection {
    enum Keys {
        static let provider = "inferenceProvider"
        static let registration = "inferenceWorkspaceRegistration"
    }
    private(set) var chatGPT: any PAInferenceConnection
    let claude: (any PAInferenceConnection)?
    let claudeAPI: (any PAInferenceConnection)?
    @ObservationIgnored private let defaults: UserDefaults
    /// The same router as human-driven work uses it: foreground lane, foreground `busy`.
    @ObservationIgnored private(set) lazy var foreground = PAForegroundInference(router: self)
    /// True while a human-driven turn (chat, Review job, setup) is running; set by the app.
    @ObservationIgnored var foregroundTurnActive: () -> Bool = { false }
    /// Finished background results waiting for the human-driven turn that started beside them.
    private var handingBack = 0
    private(set) var provider: PAProvider
    /// The registration Claude work runs under; ignored while ChatGPT is selected.
    private(set) var pinnedRegistration: String
    /// Per-chore model and reasoning settings (Settings → Connections).
    @ObservationIgnored let chores: PAChoreSettings

    init(chatGPT: any PAInferenceConnection, claude: (any PAInferenceConnection)? = nil, claudeAPI: (any PAInferenceConnection)? = nil, defaults: UserDefaults = .standard) {
        self.chatGPT = chatGPT
        self.claude = claude
        self.claudeAPI = claudeAPI
        self.defaults = defaults
        chores = PAChoreSettings(defaults: defaults)
        let stored = defaults.string(forKey: Keys.provider).flatMap(PAProvider.init(rawValue:)) ?? .chatGPT
        let pinned = defaults.string(forKey: Keys.registration) ?? ""
        pinnedRegistration = pinned
        let available = stored == .claudeCode ? claude != nil : stored == .claudeAPI ? claudeAPI != nil : true
        provider = stored.usesAnthropic && available && !pinned.isEmpty ? stored : .chatGPT
    }
    private func anthropic(_ provider: PAProvider) -> (any PAInferenceConnection)? {
        switch provider { case .claudeCode: claude; case .claudeAPI: claudeAPI; case .chatGPT: nil }
    }

    var activeID: String { provider == .chatGPT ? chatGPT.activeID : pinnedRegistration }
    var selectedModel: String { selected.selectedModel }
    /// "May background work start now": false while any request, of either lane, is in flight.
    var busy: Bool { chatGPT.busy || claude?.busy == true || claudeAPI?.busy == true || handingBack > 0 }
    var foregroundBusy: Bool { chatGPT.foregroundBusy || claude?.foregroundBusy == true || claudeAPI?.foregroundBusy == true }
    var backgroundBusy: Bool { chatGPT.backgroundBusy || claude?.backgroundBusy == true || claudeAPI?.backgroundBusy == true || handingBack > 0 }
    var usagePaused: Bool { selected.usagePaused }
    var inferenceVerified: Bool { selected.inferenceVerified }
    var hasSession: Bool { selected.hasSession }
    private var selected: any PAInferenceConnection { anthropic(provider) ?? chatGPT }
    var modelCatalogue: [String] { selected.modelCatalogue }
    /// The captured main model decides the provider, so one provider switch still covers all AI work.
    func choice(for purpose: AIRequestPurpose, main: String?) -> PAInferenceChoice {
        let main = main ?? selectedModel
        let owner = PAProvider(model: main)
        let catalogue = owner.usesAnthropic ? anthropic(owner)?.modelCatalogue ?? [] : chatGPT.modelCatalogue
        return chores.choice(for: purpose, mainModel: main, catalogue: catalogue)
    }

    /// Selecting Claude pins the registration whose data is currently shown; a
    /// Claude-only workspace receives a stable local registration instead.
    func select(_ next: PAProvider) throws {
        guard next != provider else { return }
        if next.usesAnthropic {
            guard anthropic(next) != nil else { throw PAInferenceRouteError.providerUnavailable(next) }
            let registration = !chatGPT.activeID.isEmpty ? chatGPT.activeID
                : !pinnedRegistration.isEmpty ? pinnedRegistration : "local-" + UUID().uuidString.lowercased()
            pinnedRegistration = registration
            defaults.set(registration, forKey: Keys.registration)
        }
        provider = next
        defaults.set(next.rawValue, forKey: Keys.provider)
    }

    #if DEBUG
    /// Fictional evaluations simulate accounts through ChatGPT's own state. They own their
    /// process, so this in-memory selection is never saved and never changes the human's choice.
    func useChatGPTForFictionalEvaluation() { provider = .chatGPT }
    /// Previews answer from an offline stand-in through the real router and its lanes.
    func useFictionalProvider(_ connection: any PAInferenceConnection) { chatGPT = connection; provider = .chatGPT }
    #endif

    /// A nil model means the current selection; captured models keep their provider.
    func backend(for model: String?) throws -> any PAInferenceConnection {
        let owner = model.map(PAProvider.init(model:)) ?? provider
        switch owner {
        case .claudeCode, .claudeAPI:
            guard let backend = anthropic(owner) else { throw PAInferenceRouteError.providerUnavailable(owner) }
            return backend
        case .chatGPT:
            // While Claude owns the workspace, ChatGPT may only finish that same account's captured work.
            guard provider == .chatGPT || chatGPT.activeID == pinnedRegistration else { throw PAInferenceRouteError.accountMismatch }
            return chatGPT
        }
    }

    /// A background request that a human-driven turn joined keeps running, and its job gets the
    /// result (or failure) once that turn has ended, so the job's own "is everything else idle"
    /// checks see what they always saw. A request made while a turn was already running is the
    /// turn's own or was admitted by its caller, and is never held.
    private func route<T>(_ model: String?, _ request: (any PAInferenceConnection) async throws -> T) async throws -> T {
        let backend = try backend(for: model)
        guard PAInferenceLane.current == .background, !foregroundTurnActive() else { return try await request(backend) }
        let result: Result<T, any Error>
        do { result = .success(try await request(backend)) } catch { result = .failure(error) }
        if foregroundTurnActive(), !Task.isCancelled {
            handingBack += 1; defer { handingBack -= 1 }
            // Two quiet looks, so the gap between queued chat requests is not mistaken for the end.
            var quiet = 0
            while quiet < 2 { try await Task.sleep(for: .milliseconds(100)); quiet = foregroundTurnActive() ? 0 : quiet + 1 }
        }
        return try result.get()
    }

    func streamResponse(input: [[String: String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String {
        try await route(model) { try await $0.streamResponse(input: input, instructions: instructions, model: model, effort: effort, purpose: purpose, onDelta: onDelta) }
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        try await route(model) { try await $0.toolResponse(input: input, instructions: instructions, tools: tools, model: model, purpose: purpose, onDelta: onDelta) }
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        try await route(model) { try await $0.toolResponse(input: input, instructions: instructions, tools: tools, model: model, effort: effort, purpose: purpose, onDelta: onDelta) }
    }
    func typedResult(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose) async throws -> PAResponse {
        try await route(model) { try await $0.typedResult(input: input, instructions: instructions, tools: tools, model: model, effort: effort, purpose: purpose) }
    }
}

/// The router for human-driven work. Its requests take the foreground lane and its `busy`
/// is that lane alone, so chat, Review conversations and setup never wait for background
/// AI work. Account, model and access state are the router's own and shared by both lanes.
@MainActor final class PAForegroundInference: PAInferenceConnection {
    private unowned let router: PAInferenceRouter
    init(router: PAInferenceRouter) { self.router = router }
    var activeID: String { router.activeID }
    var selectedModel: String { router.selectedModel }
    var busy: Bool { router.foregroundBusy }
    var foregroundBusy: Bool { router.foregroundBusy }
    var backgroundBusy: Bool { router.backgroundBusy }
    var usagePaused: Bool { router.usagePaused }
    var inferenceVerified: Bool { router.inferenceVerified }
    var hasSession: Bool { router.hasSession }
    var modelCatalogue: [String] { router.modelCatalogue }
    func choice(for purpose: AIRequestPurpose, main: String?) -> PAInferenceChoice { router.choice(for: purpose, main: main) }
    func streamResponse(input: [[String: String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String {
        try await PAInferenceLane.$current.withValue(.foreground) { try await router.streamResponse(input: input, instructions: instructions, model: model, effort: effort, purpose: purpose, onDelta: onDelta) }
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        try await PAInferenceLane.$current.withValue(.foreground) { try await router.toolResponse(input: input, instructions: instructions, tools: tools, model: model, purpose: purpose, onDelta: onDelta) }
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        try await PAInferenceLane.$current.withValue(.foreground) { try await router.toolResponse(input: input, instructions: instructions, tools: tools, model: model, effort: effort, purpose: purpose, onDelta: onDelta) }
    }
    func typedResult(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose) async throws -> PAResponse {
        try await PAInferenceLane.$current.withValue(.foreground) { try await router.typedResult(input: input, instructions: instructions, tools: tools, model: model, effort: effort, purpose: purpose) }
    }
}
