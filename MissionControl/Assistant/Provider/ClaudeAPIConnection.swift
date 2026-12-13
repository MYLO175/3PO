import Foundation
import Observation
import Security

/// Where the person's API key is kept. The app uses the Keychain; previews and checks
/// use memory, so a fictional copy never reads or writes a real key.
struct ClaudeAPIKeyStore {
    var read: () throws -> String?
    var write: (String) throws -> Void
    var delete: () throws -> Void

    static let keychain: ClaudeAPIKeyStore = {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.mylomichael.missioncontrol.claude-api", kSecAttrAccount as String: "api-key"]
        func failure(_ status: OSStatus) -> ClaudeCodeError { .message("Keychain access failed (\(status)).") }
        return .init(read: {
            var request = query; request[kSecReturnData as String] = true; request[kSecMatchLimit as String] = kSecMatchLimitOne
            var value: CFTypeRef?
            let status = SecItemCopyMatching(request as CFDictionary, &value)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let data = value as? Data else { throw failure(status) }
            return String(data: data, encoding: .utf8)
        }, write: { key in
            var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: Data(key.utf8)] as CFDictionary)
            if status == errSecItemNotFound {
                var item = query; item[kSecValueData as String] = Data(key.utf8)
                item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                status = SecItemAdd(item as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw failure(status) }
        }, delete: {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
        })
    }()

    static func memory() -> ClaudeAPIKeyStore {
        final class Box: @unchecked Sendable { var key: String? }
        let box = Box()
        return .init(read: { box.key }, write: { box.key = $0 }, delete: { box.key = nil })
    }

    /// Any preview, validation, render or evaluation launch stays away from the Keychain.
    static var forThisLaunch: ClaudeAPIKeyStore {
        ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--preview") || $0.hasPrefix("--validate") || $0.hasPrefix("--render") || $0.hasPrefix("--evaluation") } ? memory() : keychain
    }
}

private final class ClaudeAPINoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// Runs inference on Anthropic's API with the person's own key, paid from their Console
/// credits (approved 12 November). Each round is one streamed Messages request to
/// api.anthropic.com; 3PO runs the tools itself, exactly as for the other providers.
/// The key lives in the Keychain, is sent only to that host and is never logged or shown.
@MainActor @Observable final class ClaudeAPIConnection: PAInferenceConnection {
    enum Keys {
        static let model = "claudeAPIModel", verifiedModel = "claudeAPIVerifiedModel", paused = "claudeAPIUsagePaused", keySaved = "claudeAPIKeySaved"
    }
    static let models: [ClaudeCodeModel] = [
        .init(id: PAProvider.claudeAPIModelTag + "claude-sonnet-5-5", name: "Claude Sonnet 5.5"),
        .init(id: PAProvider.claudeAPIModelTag + "claude-haiku-5-5", name: "Claude Haiku 5.5"),
        .init(id: PAProvider.claudeAPIModelTag + "claude-opus-5-5", name: "Claude Opus 5.5"),
        .init(id: PAProvider.claudeAPIModelTag + "claude-fable-5-2", name: "Claude Fable 5.2"),
    ]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let store: ClaudeAPIKeyStore
    /// Read from the store on first use, so launching never touches the Keychain.
    @ObservationIgnored private var key: String?
    @ObservationIgnored weak var usageStore: AIUsageStore?

    /// Remembered so background work is ready after relaunch without a Keychain read at construction.
    private(set) var keySaved: Bool { didSet { defaults.set(keySaved, forKey: Keys.keySaved) } }
    var selectedModel: String { didSet { defaults.set(selectedModel, forKey: Keys.model) } }
    var modelCatalogue: [String] { Self.models.map(\.id) }
    private(set) var verifiedModel: String?
    private(set) var usagePaused: Bool { didSet { defaults.set(usagePaused, forKey: Keys.paused) } }
    /// A foreground and a background request may overlap: each is its own HTTP request.
    private var lanes = PAInferenceLaneState()
    var busy: Bool { lanes.busy }
    var foregroundBusy: Bool { lanes.foreground }
    var backgroundBusy: Bool { lanes.background }
    var message: String

    init(defaults: UserDefaults = .standard, store: ClaudeAPIKeyStore = .forThisLaunch) {
        self.defaults = defaults
        self.store = store
        keySaved = defaults.bool(forKey: Keys.keySaved)
        selectedModel = defaults.string(forKey: Keys.model) ?? Self.models[0].id
        verifiedModel = defaults.string(forKey: Keys.verifiedModel)
        usagePaused = defaults.bool(forKey: Keys.paused)
        message = defaults.bool(forKey: Keys.keySaved) ? "An API key is saved on this Mac." : "Paste an API key from the Claude Console to use your API credits."
    }

    var hasSession: Bool { keySaved }
    var inferenceVerified: Bool { hasSession && verifiedModel != nil }
    /// The workspace registration the router pinned for Claude work.
    var activeID: String { defaults.string(forKey: PAInferenceRouter.Keys.registration) ?? "" }

    /// Saves a pasted key after a format check only; Check access proves it works.
    func saveKey(_ text: String) {
        do {
            let valid = try ClaudeAPIRequest.validatedKey(text)
            try store.write(valid)
            key = valid; keySaved = true
            verifiedModel = nil; defaults.removeObject(forKey: Keys.verifiedModel)
            usagePaused = false
            message = "Key saved in your Keychain. Run the access check to start using it."
        } catch ClaudeAPIRequest.Failure.invalidKey {
            message = "That doesn't look like a Claude API key. Copy a key that starts with sk-ant- from the Console's API keys page."
        } catch { message = error.localizedDescription }
    }

    func removeKey() {
        do {
            try store.delete()
            key = nil; keySaved = false
            verifiedModel = nil; defaults.removeObject(forKey: Keys.verifiedModel)
            message = "The key was removed from this Mac. It still exists in the Console until you delete it there."
        } catch { message = error.localizedDescription }
    }

    /// One short, source-free request that confirms the key and the selected model work.
    func checkAccess() async {
        let model = selectedModel
        message = "Checking API access with \(Self.models.first { $0.id == model }?.name ?? model)…"
        do {
            let reply = try await perform(input: [["role": "user", "content": "Reply with exactly: 3PO connection works."]], instructions: "", tools: [],
                                          model: model, effort: "low", purpose: .connectionCheck, mode: .text, onDelta: { _ in }).text
            guard reply.contains("connection works"), selectedModel == model else { throw ClaudeCodeError.message("The access check didn't complete. Try again.") }
            verifiedModel = model; defaults.set(model, forKey: Keys.verifiedModel)
            usagePaused = false
            message = "The Claude API is ready. Personal sources were not sent."
        } catch { message = error.localizedDescription }
    }

    func streamResponse(input: [[String: String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String {
        let note = "When these instructions ask for JSON, reply with the raw JSON value only: no code fences or commentary."
        let text = try await perform(input: input.map { $0 as [String: Any] }, instructions: instructions.isEmpty ? note : instructions + "\n\n" + note, tools: [],
                                     model: model ?? selectedModel, effort: effort, purpose: purpose, mode: .text, onDelta: onDelta).text
        return ClaudeCodeTranscript.unfenced(text)
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        try await toolResponse(input: input, instructions: instructions, tools: tools, model: model, effort: "medium", purpose: purpose, onDelta: onDelta)
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        try await perform(input: input, instructions: instructions, tools: tools, model: model, effort: effort, purpose: purpose, mode: tools.isEmpty ? .text : .tools, onDelta: onDelta)
    }
    /// Current Claude models refuse a forced tool choice, so the single tool is offered
    /// and the instructions require it. A reply without the call is not accepted. The API
    /// doesn't enforce the schema's bounds, so a result that breaks them gets one correction
    /// request (`ClaudeAPITypedCorrection`), as Claude Code's `--json-schema` mode does.
    func typedResult(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose) async throws -> PAResponse {
        let tool = try ClaudeCodeTranscript.typedTool(tools)
        let note = "Return your result by calling the \(tool.name) tool exactly once. Do not reply with text."
        let instructions = instructions.isEmpty ? note : instructions + "\n\n" + note
        return try await ClaudeAPITypedCorrection.run(input: input, tool: tool) { input in
            try await perform(input: input, instructions: instructions, tools: tools, model: model, effort: effort, purpose: purpose, mode: .typed, onDelta: { _ in })
        }
    }

    private enum Mode { case text, tools, typed }

    private func perform(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String,
                         purpose: AIRequestPurpose, mode: Mode, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        let lane: PAInferenceLane? = purpose == .connectionCheck ? nil : PAInferenceLane.current
        guard !lanes.isBusy(lane) else { throw ClaudeCodeError.message("Another Claude API request is in progress.") }
        guard purpose == .connectionCheck || (!usagePaused && inferenceVerified) else {
            throw ClaudeCodeError.message(usagePaused ? "Claude API requests are paused because this month's API credits are used up. Run Check access in Settings once they refill."
                                                      : "Finish setting up the Claude API in Settings first.")
        }
        _ = lanes.claim(lane); defer { lanes.release(lane) }
        if key == nil { key = try? store.read() }
        guard let key else { keySaved = false; throw ClaudeCodeError.message("No API key is saved on this Mac. Paste one in Settings.") }
        let registration = activeID
        let request = try ClaudeCodeTranscript.request(input: input, instructions: instructions, tools: mode == .text ? [] : tools)
        let body = try ClaudeAPIRequest.body(model: model, effort: effort, system: request.system, content: request.message["message"].flatMap { ($0 as? [String: Any])?["content"] as? [[String: Any]] } ?? [], tools: request.tools, cacheTail: mode == .tools, cacheSystem: ClaudeAPIRequest.cachesSystem(purpose))
        let urlRequest = try ClaudeAPIRequest.request(key: key, body: body)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCache = nil; configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: ClaudeAPINoRedirects(), delegateQueue: nil)
        let deadline = InferenceDeadline(session: session, seconds: 300)
        defer { deadline.stop(); session.invalidateAndCancel() }
        var stream = ClaudeAPIStream()
        var status: Int?
        let usage = usageStore?.begin(registration: registration, model: model, purpose: purpose, effort: effort)
        do {
            let (bytes, response) = try await session.bytes(for: urlRequest)
            guard let http = response as? HTTPURLResponse, http.url?.host == ClaudeAPIRequest.endpoint.host else { throw ClaudeAPIStream.Failure.invalid }
            status = http.statusCode
            guard http.statusCode == 200 else {
                var data = Data()
                for try await byte in bytes { data.append(byte); if data.count > 64_000 { break } }
                throw ClaudeAPIRequest.classify(status: http.statusCode, body: data)
            }
            for try await line in bytes.lines {
                if let delta = try stream.line(line) { onDelta(delta) }
                if stream.finished { break }
            }
            try stream.completed()
            let calls = try stream.toolUses.map { try ClaudeCodeTranscript.call(id: $0.id, name: ClaudeCodeTranscript.toolPrefix + $0.name, input: $0.input, tools: request.tools) }
            if mode == .typed, calls.count != 1 { throw ClaudeAPIStream.Failure.invalid }
            let text = mode == .typed ? "" : stream.text
            usageStore?.finish(usage, outcome: .completed, tokens: stream.reportedTokens, httpStatus: status)
            return .init(text: text, output: ClaudeCodeTranscript.output(text: text, calls: calls), calls: calls)
        } catch {
            usageStore?.finish(usage, outcome: Task.isCancelled ? .interrupted : .failed, tokens: stream.reportedTokens, httpStatus: status)
            throw describe(error, timedOut: deadline.didExpire)
        }
    }

    /// Only the category of a failure reaches the person; API text is never shown verbatim.
    private func describe(_ error: Error, timedOut: Bool) -> Error {
        if error is CancellationError || (Task.isCancelled && !timedOut) { return CancellationError() }
        if timedOut { return ClaudeCodeError.message("Claude didn't finish within five minutes. Nothing further was run.") }
        switch error {
        case ClaudeAPIStream.Failure.creditsExhausted:
            usagePaused = true
            return ClaudeCodeError.message("This month's API credits are used up, so new AI requests are paused. They refill on your next billing date; until then you can switch provider in Settings.")
        case ClaudeAPIStream.Failure.keyRejected:
            verifiedModel = nil; defaults.removeObject(forKey: Keys.verifiedModel)
            return ClaudeCodeError.message("Anthropic didn't accept the saved API key. Paste a current key in Settings.")
        case ClaudeAPIStream.Failure.notAllowed: return ClaudeCodeError.message("This API key isn't allowed to use that model. Choose another model in Settings.")
        case ClaudeAPIStream.Failure.modelUnavailable: return ClaudeCodeError.message("That model isn't available to this API key. Choose another model in Settings.")
        case ClaudeAPIStream.Failure.rateLimited: return ClaudeCodeError.message("The Claude API is limiting requests for this key right now. Nothing was changed; try again shortly.")
        case ClaudeAPIStream.Failure.overloaded: return ClaudeCodeError.message("Claude is temporarily overloaded. Nothing was changed; try again shortly.")
        case ClaudeAPIStream.Failure.refused: return ClaudeCodeError.message("Claude declined this request.")
        case ClaudeAPIStream.Failure.truncated: return ClaudeCodeError.message("Claude's reply was cut off before it finished.")
        case is ClaudeCodeError: return error
        case is URLError: return ClaudeCodeError.message("3PO couldn't reach the Claude API. Check your internet connection; nothing further was run.")
        default: return ClaudeCodeError.message("Claude couldn't complete this request. Nothing further was run.")
        }
    }
}
