import Foundation

/// One human-driven request (chat, a Review conversation, setup and the checks inside
/// such a turn) may run beside one background request (9 November). Unmarked work is
/// background; `PAForegroundInference` marks the foreground for the length of one request.
enum PAInferenceLane: Sendable {
    case foreground, background
    @TaskLocal static var current: PAInferenceLane = .background
}

/// A heartbeat charges each provider request to its daily call allowance before sending it.
/// A provider that sends a second request of its own for one job (the Claude API's single
/// typed-result correction, 13 December) calls this first and skips that request if it throws.
/// Heartbeat children run with it set to their run's claim; elsewhere it is nil and nothing is claimed.
enum PAInferenceAllowance {
    @TaskLocal static var claim: (@MainActor () throws -> Void)?
}

/// Which of a provider's two lanes are taken. Account work and access checks claim
/// both (`nil`), so they still exclude every request.
struct PAInferenceLaneState: Equatable {
    private(set) var foreground = false, background = false
    var busy: Bool { foreground || background }
    func isBusy(_ lane: PAInferenceLane?) -> Bool {
        switch lane { case .foreground: foreground; case .background: background; case nil: busy }
    }
    /// False leaves the state unchanged: the lane already holds a request.
    mutating func claim(_ lane: PAInferenceLane?) -> Bool {
        guard !isBusy(lane) else { return false }
        if lane != .background { foreground = true }
        if lane != .foreground { background = true }
        return true
    }
    mutating func release(_ lane: PAInferenceLane?) {
        if lane != .background { foreground = false }
        if lane != .foreground { background = false }
    }
}

/// Foreground and learning inference state, independent of credentials, settings UI
/// and the transport implementation. The production connection owns those details.
@MainActor protocol PAInferenceConnection: AnyObject {
    var activeID: String { get }
    var selectedModel: String { get }
    /// Any request or account work in flight: "may background work start now".
    var busy: Bool { get }
    /// Human-driven work asks only this. A provider with one slot reports `busy` for both.
    var foregroundBusy: Bool { get }
    var backgroundBusy: Bool { get }
    var usagePaused: Bool { get }
    var inferenceVerified: Bool { get }
    var hasSession: Bool { get }
    func streamResponse(input: [[String: String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse
    /// One required typed result from a single-tool namespace. A provider without
    /// forced tool choice may return it from a schema-constrained mode instead.
    func typedResult(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose) async throws -> PAResponse
    /// The provider's model IDs, empty while unknown.
    var modelCatalogue: [String] { get }
    /// The model and reasoning level a job captures before it yields. `main` is the job's
    /// captured main model (nil: the current selection). The router applies the per-chore settings.
    func choice(for purpose: AIRequestPurpose, main: String?) -> PAInferenceChoice
}

/// A captured model and reasoning level for one job.
struct PAInferenceChoice: Equatable, Sendable { var model: String; var effort: String }

/// Conformers must implement `streamResponse` and the effort-free `toolResponse`
/// themselves. The same-signature methods below only add default arguments and
/// would call themselves forever if a conformer omitted them.
extension PAInferenceConnection {
    var foregroundBusy: Bool { busy }
    var backgroundBusy: Bool { busy }
    var modelCatalogue: [String] { [] }
    /// Connections without per-chore settings keep their main model at medium.
    func choice(for purpose: AIRequestPurpose, main: String?) -> PAInferenceChoice { .init(model: main ?? selectedModel, effort: "medium") }
    func choice(for purpose: AIRequestPurpose) -> PAInferenceChoice { choice(for: purpose, main: nil) }
    // No default arguments: an omitted argument would statically select this
    // implementation and bypass a provider's own typedResult.
    func typedResult(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose) async throws -> PAResponse {
        try await toolResponse(input: input, instructions: instructions, tools: tools, model: model, effort: effort, purpose: purpose) { _ in }
    }
    /// Existing implementations retain their normal effort unless they support an explicit level.
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        try await toolResponse(input: input, instructions: instructions, tools: tools, model: model, purpose: purpose, onDelta: onDelta)
    }
    func streamResponse(input: [[String: String]], instructions: String, model: String? = nil, effort: String = "medium", purpose: AIRequestPurpose = .conversation, onDelta: @escaping (String) -> Void) async throws -> String {
        try await streamResponse(input: input, instructions: instructions, model: model, effort: effort, purpose: purpose, onDelta: onDelta)
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose = .conversation, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        try await toolResponse(input: input, instructions: instructions, tools: tools, model: model, purpose: purpose, onDelta: onDelta)
    }
}
