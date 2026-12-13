import Foundation

/// Pure request building, pricing and error classification for Anthropic's Messages
/// API. No key, network or provider state lives here.
enum ClaudeAPIRequest {
    enum Failure: Error, Equatable { case invalidModel, invalidEffort, invalidKey }

    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let version = "2026-10-21"
    /// Streaming requests can afford a generous ceiling; it is a limit, not a spend.
    static let maxTokens = 64_000
    private static let modelName = try! NSRegularExpression(pattern: "^claude-[a-z0-9.-]{1,60}$")

    /// Strips 3PO's routing tag; anything else is refused before a request is built.
    static func apiModel(_ model: String) throws -> String {
        guard model.hasPrefix(PAProvider.claudeAPIModelTag) else { throw Failure.invalidModel }
        let name = String(model.dropFirst(PAProvider.claudeAPIModelTag.count))
        guard modelName.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil else { throw Failure.invalidModel }
        return name
    }

    /// A standard API key as pasted from the Console. Admin keys manage an organisation
    /// and are refused; the text is never logged or echoed.
    static func validatedKey(_ text: String) throws -> String {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("sk-ant-"), !key.hasPrefix("sk-ant-admin"), (20...400).contains(key.utf8.count),
              key.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value < 127 }) else { throw Failure.invalidKey }
        return key
    }

    /// `content` is the single user message's blocks and `tools` are 3PO's flattened
    /// definitions (`name`, `description`, `inputSchema`), both from `ClaudeCodeTranscript`.
    ///
    /// Caching: tools and the system prompt are the stable prefix and always get a
    /// breakpoint. The message tail gets one only when `cacheTail` is set: in a tool round
    /// the next round resends the same transcript plus results. A one-off job (an email
    /// check, a brief, a typed result) never reuses its tail, so writing it to the cache
    /// would only cost more.
    ///
    /// The system breakpoint is a five-minute cache write at 1.25x input. It pays back only
    /// when another request with the same tools and system prompt follows inside five
    /// minutes (`cachesSystem`); otherwise `cacheSystem` is false and nothing is written.
    static func body(model: String, effort: String, system: String, content: [[String: Any]], tools: [[String: Any]], cacheTail: Bool, cacheSystem: Bool = true) throws -> [String: Any] {
        guard PAReasoningEffort(rawValue: effort) != nil else { throw Failure.invalidEffort }
        let cache: [String: Any] = ["type": "ephemeral"]
        var blocks = content
        if cacheTail, var last = blocks.popLast() { last["cache_control"] = cache; blocks.append(last) }
        var body: [String: Any] = ["model": try apiModel(model), "max_tokens": maxTokens, "stream": true,
                                   "output_config": ["effort": effort], "messages": [["role": "user", "content": blocks]]]
        if !system.isEmpty { body["system"] = [cacheSystem ? ["type": "text", "text": system, "cache_control": cache] : ["type": "text", "text": system]] }
        if !tools.isEmpty {
            body["tools"] = tools.map { ["name": $0["name"] ?? "", "description": $0["description"] ?? "", "input_schema": $0["inputSchema"] ?? ["type": "object"]] }
        }
        return body
    }

    /// Jobs whose requests repeat the same tools and system prompt within minutes (12 November):
    /// chat and setup tool rounds, the action check that follows them, mail search, and the
    /// email stage (several emails per run under one guide). Suggestions, the brief, learning,
    /// organisation and placement send one request per run, and their result schema lists
    /// that run's own IDs ahead of the system prompt, so a write there is never read back.
    static func cachesSystem(_ purpose: AIRequestPurpose) -> Bool {
        [.conversation, .setup, .intentCheck, .mailSearch, .emailReview, .replyDraft].contains(purpose)
    }

    static func request(key: String, body: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(version, forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// Only the category of an API error reaches the person; its text is never shown.
    static func classify(status: Int, body: Data) -> ClaudeAPIStream.Failure {
        let error = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["error"] as? [String: Any]
        return classify(status: status, type: error?["type"] as? String ?? "", message: error?["message"] as? String ?? "")
    }
    static func classify(status: Int, type: String, message: String) -> ClaudeAPIStream.Failure {
        let text = message.lowercased()
        if status == 402 || type == "billing_error" || text.contains("credit balance") { return .creditsExhausted }
        if status == 401 || type == "authentication_error" { return .keyRejected }
        if status == 403 || type == "permission_error" { return .notAllowed }
        if status == 404 || type == "not_found_error" { return .modelUnavailable }
        if status == 429 || type == "rate_limit_error" { return .rateLimited }
        if status >= 500 || type == "overloaded_error" || type == "api_error" { return .overloaded }
        return .failed
    }
}

/// Parses the server-sent events of one streamed Messages API response. Tool calls
/// count only once their content block is complete, and the round is accepted only
/// after `message_stop`.
struct ClaudeAPIStream {
    enum Failure: Error, Equatable {
        case invalid, oversized, refused, truncated, interrupted, failed
        case creditsExhausted, keyRejected, notAllowed, modelUnavailable, rateLimited, overloaded
    }

    private(set) var text = ""
    private(set) var toolUses: [ClaudeCodeStream.ToolUse] = []
    private(set) var finished = false
    private(set) var stopReason: String?
    private var partial: [Int: (id: String, name: String, json: String)] = [:]
    private var usage: (input: Int, cacheRead: Int, cacheWrite: Int, output: Int)?

    /// Whatever the stream has reported so far, so an interrupted call still records its input.
    var reportedTokens: AIReportedTokens? {
        guard let usage else { return nil }
        let input = usage.input + usage.cacheRead + usage.cacheWrite
        let tokens = AIReportedTokens(input: input, output: usage.output, total: input + usage.output, cachedInput: usage.cacheRead, cacheWriteInput: usage.cacheWrite)
        return tokens.valid ? tokens : nil
    }

    /// One line of the response body. Returns a text delta to show, if the line carried one.
    mutating func line(_ raw: String) throws -> String? {
        guard raw.hasPrefix("data:") else { return nil }
        return try event(String(raw.dropFirst(5)).trimmingCharacters(in: .whitespaces))
    }

    mutating func event(_ raw: String) throws -> String? {
        guard raw.utf8.count <= 1_000_000 else { throw Failure.oversized }
        guard !finished else { return nil }
        guard let event = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any], let type = event["type"] as? String else { throw Failure.invalid }
        switch type {
        case "message_start":
            if let reported = (event["message"] as? [String: Any])?["usage"] as? [String: Any] {
                usage = (Self.int(reported["input_tokens"]), Self.int(reported["cache_read_input_tokens"]), Self.int(reported["cache_creation_input_tokens"]), Self.int(reported["output_tokens"]))
            }
        case "content_block_start":
            if let index = event["index"] as? Int, let block = event["content_block"] as? [String: Any], block["type"] as? String == "tool_use" {
                guard let id = block["id"] as? String, let name = block["name"] as? String, !id.isEmpty, !name.isEmpty else { throw Failure.invalid }
                partial[index] = (id, name, "")
            }
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any] else { throw Failure.invalid }
            if delta["type"] as? String == "text_delta", let piece = delta["text"] as? String { text += piece; return piece }
            if delta["type"] as? String == "input_json_delta", let index = event["index"] as? Int, let json = delta["partial_json"] as? String, partial[index] != nil {
                partial[index]!.json += json
                guard partial[index]!.json.utf8.count <= 32_000 else { throw Failure.oversized }
            }
        case "content_block_stop":
            if let index = event["index"] as? Int, let block = partial.removeValue(forKey: index) {
                guard toolUses.count < 12, !toolUses.contains(where: { $0.id == block.id }),
                      let input = try? JSONSerialization.jsonObject(with: Data((block.json.isEmpty ? "{}" : block.json).utf8)) as? [String: Any] else { throw Failure.invalid }
                toolUses.append(.init(id: block.id, name: block.name, input: input))
            }
        case "message_delta":
            if let reported = event["usage"] as? [String: Any], var current = usage {
                current.output = Self.int(reported["output_tokens"])
                // The final counts may restate input; keep the larger so nothing is lost.
                current.input = max(current.input, Self.int(reported["input_tokens"]))
                current.cacheRead = max(current.cacheRead, Self.int(reported["cache_read_input_tokens"]))
                current.cacheWrite = max(current.cacheWrite, Self.int(reported["cache_creation_input_tokens"]))
                usage = current
            }
            if let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String {
                stopReason = reason
                if reason == "max_tokens" || reason == "model_context_window_exceeded" { throw Failure.truncated }
                if reason == "refusal" { throw Failure.refused }
            }
        case "message_stop":
            guard partial.isEmpty, stopReason != nil else { throw Failure.invalid }
            // A round that stops for tools must carry them, and no other round may.
            guard (stopReason == "tool_use") == !toolUses.isEmpty else { throw Failure.invalid }
            finished = true
        case "error":
            let error = event["error"] as? [String: Any]
            throw ClaudeAPIRequest.classify(status: 0, type: error?["type"] as? String ?? "", message: error?["message"] as? String ?? "")
        default: break
        }
        return nil
    }

    /// A response that ended before `message_stop` is never accepted.
    func completed() throws { guard finished else { throw Failure.interrupted } }

    private static func int(_ value: Any?) -> Int {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue >= 0, number.doubleValue <= 1_000_000_000 else { return 0 }
        return number.intValue
    }
}

/// One correction turn for a typed result that breaks its own schema (13 December). Claude Code's
/// `--json-schema` enforces bounds such as `maxItems` and `maxLength`; the Messages API does not
/// (and `strict` tools don't support them), so a context-page result citing more passages than
/// allowed failed every run. A valid first answer comes back unchanged with no extra request.
/// An invalid one gets exactly one more request showing Claude its call and a tool error listing
/// the problems, the shape of a chat tool round; a second invalid answer fails naming the first
/// broken bound. Never a third request. Inside a heartbeat the correction first claims a call from
/// the run's allowance (`PAInferenceAllowance`); if none is left, the first answer goes back
/// unchanged and the job's own decoding judges it, as it did before.
enum ClaudeAPITypedCorrection {
    struct Failure: LocalizedError, Equatable {
        var violations: [String]
        var errorDescription: String? {
            "Claude's result still broke its limits after one correction (\(violations.first ?? "unknown problem")), so 3PO didn't use it. Nothing was saved from it."
        }
    }

    /// What is wrong with a typed response's single call, measured on the filled arguments the job will decode.
    static func violations(_ response: PAResponse, tool: (name: String, schema: [String: Any])) -> [String] {
        guard response.calls.count == 1, let call = response.calls.first, call.namespace == ClaudeCodeTranscript.serverName, call.name == tool.name else { return [] }
        return TypedResultSchemaCheck.violations(arguments: call.arguments, schema: tool.schema)
    }

    /// The original input, then Claude's call and a tool error naming each problem, as a chat tool round
    /// passes earlier calls and outputs; `ClaudeCodeTranscript.request` renders it into one message.
    static func input(_ input: [[String: Any]], response: PAResponse, tool name: String, violations: [String]) throws -> [[String: Any]] {
        guard let call = response.calls.first else { throw ClaudeAPIStream.Failure.invalid }
        let error: [String: Any] = [
            "error": "This \(name) result breaks the tool's schema, so 3PO did not use it. Nothing was saved.",
            "stage": "result_schema",
            "violations": violations,
            "instruction": "Call \(name) again exactly once with the complete corrected result: every field and item, not only the changed parts. Keep what was valid and fix each listed problem within the schema's limits. Do not reply with text.",
        ]
        let output = String(decoding: try JSONSerialization.data(withJSONObject: error, options: [.sortedKeys]), as: UTF8.self)
        return input + response.output + [["type": "function_call_output", "call_id": call.id, "output": output]]
    }

    /// `request` sends one typed request (the provider's `perform`, so each one is in the usage log).
    @MainActor static func run(input: [[String: Any]], tool: (name: String, schema: [String: Any]),
                               request: ([[String: Any]]) async throws -> PAResponse) async throws -> PAResponse {
        let first = try await request(input)
        let problems = violations(first, tool: tool)
        guard !problems.isEmpty else { return first }
        // A stopped job spends no allowance on a correction it would never send.
        try Task.checkCancellation()
        if let claim = PAInferenceAllowance.claim {
            do { try claim() } catch { return first }
        }
        let second = try await request(try self.input(input, response: first, tool: tool.name, violations: problems))
        let remaining = violations(second, tool: tool)
        guard remaining.isEmpty else { throw Failure(violations: remaining) }
        return second
    }
}

/// A rough cost for recorded calls, so the person can see how fast credits go.
/// Prices are US dollars per million tokens as published on 3 November 2026; cache
/// writes cost 1.25 times the input price. The Console holds the exact figure.
enum ClaudeAPIPricing {
    struct Price { var input: Double; var output: Double; var cacheRead: Double }
    static let prices: [String: Price] = [
        "claude-sonnet-5-5": .init(input: 2, output: 10, cacheRead: 0.10),
        "claude-opus-5-5": .init(input: 4, output: 20, cacheRead: 0.20),
        "claude-haiku-5-5": .init(input: 0.10, output: 0.50, cacheRead: 0.01),
        "claude-fable-5-2": .init(input: 8, output: 40, cacheRead: 0.20),
    ]
    /// Nil for a model without a known price or a call without token counts.
    static func cost(model: String, tokens: AIReportedTokens?) -> Double? {
        guard let tokens, model.hasPrefix(PAProvider.claudeAPIModelTag), let price = prices[String(model.dropFirst(PAProvider.claudeAPIModelTag.count))] else { return nil }
        let read = tokens.cachedInput ?? 0, write = tokens.cacheWriteInput ?? 0, plain = max(0, tokens.input - read - write)
        return (Double(plain) * price.input + Double(write) * price.input * 1.25 + Double(read) * price.cacheRead + Double(tokens.output) * price.output) / 1_000_000
    }
    static func estimate(_ records: [AIUsageRecord]) -> Double { records.compactMap { cost(model: $0.model, tokens: $0.tokens) }.reduce(0, +) }
}
