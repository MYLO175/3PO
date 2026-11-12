import Foundation

private func check(_ condition: @autoclosure () throws -> Bool, _ note: String) { if (try? condition()) != true { fatalError("Claude API check failed: " + note) } }
private func json(_ object: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self) }
private func data(_ object: [String: Any]) -> String { "data: " + json(object) }
private func expectFailure(_ expected: ClaudeAPIStream.Failure, _ lines: [String], _ note: String) {
    var stream = ClaudeAPIStream()
    do { for line in lines { _ = try stream.line(line) }; try stream.completed(); fatalError("Claude API check failed: " + note) }
    catch let failure as ClaudeAPIStream.Failure { check(failure == expected, note + " (got \(failure))") }
    catch { fatalError("Claude API check failed: " + note) }
}

private let apiModel = PAProvider.claudeAPIModelTag + "claude-sonnet-5-5"
private let calendarTool: [String: Any] = ["type": "function", "name": "read_calendar", "description": "Read fictional occurrences.", "strict": true,
    "parameters": ["type": "object", "additionalProperties": false, "required": ["calendar", "end", "start"],
                   "properties": ["start": ["type": "string"], "end": ["type": "string"], "calendar": ["type": ["string", "null"]]]]]
private let namespace: [[String: Any]] = [["type": "namespace", "name": "pa", "description": "Fictional", "tools": [calendarTool]]]
private let start = data(["type": "message_start", "message": ["id": "msg_fictional", "usage": ["input_tokens": 10, "cache_read_input_tokens": 100, "cache_creation_input_tokens": 5, "output_tokens": 1]]])

@MainActor private final class FictionalBackend: PAInferenceConnection {
    var activeID: String, selectedModel: String
    var busy = false, usagePaused = false, inferenceVerified = true, hasSession = true
    var modelCatalogue: [String] = []
    private(set) var models: [String?] = []
    init(activeID: String, selectedModel: String) { self.activeID = activeID; self.selectedModel = selectedModel }
    func streamResponse(input: [[String: String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String { models.append(model); return "{}" }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        models.append(model); return .init(text: "", output: [], calls: [])
    }
}

private func requestChecks() throws {
    check(PAProvider(model: apiModel) == .claudeAPI && PAProvider(model: PAProvider.claudeModelTag + "claude-sonnet-5-5") == .claudeCode, "each tag routes to its own provider")
    check(PAProvider(model: "claude-sonnet-5-5") == .chatGPT, "an untagged model never routes to the API")
    check(try ClaudeAPIRequest.apiModel(apiModel) == "claude-sonnet-5-5", "the tag is stripped")
    for model in ["claude-sonnet-5-5", PAProvider.claudeModelTag + "claude-sonnet-5-5", PAProvider.claudeAPIModelTag + "gpt-6", PAProvider.claudeAPIModelTag + "claude sonnet\"}"] {
        check((try? ClaudeAPIRequest.apiModel(model)) == nil, "refuses model " + model)
    }

    let key = "sk-ant-api03-" + String(repeating: "f", count: 40)
    check(try ClaudeAPIRequest.validatedKey("  " + key + "\n") == key, "a pasted key is trimmed")
    for bad in ["", "hello", "sk-ant-admin01-" + String(repeating: "f", count: 40), "sk-ant-short", "sk-ant-api03-has space" + String(repeating: "f", count: 20), "sk-proj-" + String(repeating: "f", count: 40)] {
        check((try? ClaudeAPIRequest.validatedKey(bad)) == nil, "refuses a malformed or admin key")
    }

    // A tool round: tools and system are the cached prefix; the transcript tail is cached for the next round.
    let chat: [[String: Any]] = [
        ["role": "developer", "content": [["type": "input_text", "text": "Stable fictional policy."]]],
        ["role": "user", "content": [["type": "input_text", "text": "What's on tomorrow?"]]],
        ["type": "function_call", "call_id": "call_1", "name": "read_calendar", "arguments": "{}"],
        ["type": "function_call_output", "call_id": "call_1", "output": "Fictional dentist 09:00"],
    ]
    let round = try ClaudeCodeTranscript.request(input: chat, instructions: "You are a fictional assistant.", tools: namespace)
    let content = (round.message["message"] as! [String: Any])["content"] as! [[String: Any]]
    let body = try ClaudeAPIRequest.body(model: apiModel, effort: "low", system: round.system, content: content, tools: round.tools, cacheTail: true)
    check(body["model"] as? String == "claude-sonnet-5-5" && body["stream"] as? Bool == true && body["max_tokens"] as? Int == 64_000, "model, streaming and ceiling")
    check((body["output_config"] as? [String: Any])?["effort"] as? String == "low", "effort is sent in output_config")
    for absent in ["thinking", "temperature", "top_p", "top_k", "tool_choice", "fallbacks"] { check(body[absent] == nil, absent + " is never sent") }
    let system = body["system"] as! [[String: Any]]
    check(system.count == 1 && (system[0]["text"] as! String).contains("Stable fictional policy.") && system[0]["cache_control"] != nil, "the system prompt carries a cache breakpoint")
    let tools = body["tools"] as! [[String: Any]]
    check(tools.count == 1 && tools[0]["name"] as? String == "read_calendar" && tools[0]["input_schema"] != nil && tools[0]["inputSchema"] == nil && tools[0]["strict"] == nil, "tools use the API's field names")
    let messages = body["messages"] as! [[String: Any]]
    let blocks = messages[0]["content"] as! [[String: Any]]
    check(messages.count == 1 && messages[0]["role"] as? String == "user" && blocks.count == content.count, "one user message")
    check(blocks.last?["cache_control"] != nil && blocks.dropLast().allSatisfy { $0["cache_control"] == nil }, "only the transcript tail is marked in a tool round")

    // A one-off job never writes its tail to the cache.
    let single = try ClaudeCodeTranscript.request(input: [["role": "user", "content": "Fictional email body."]], instructions: "Assess this fictional email.", tools: [])
    let once = try ClaudeAPIRequest.body(model: apiModel, effort: "medium", system: single.system, content: (single.message["message"] as! [String: Any])["content"] as! [[String: Any]], tools: [], cacheTail: false)
    let typed = try ClaudeAPIRequest.body(model: apiModel, effort: "medium", system: single.system, content: [["type": "text", "text": "x"]], tools: round.tools, cacheTail: false)
    check(typed["tools"] != nil && ((typed["messages"] as! [[String: Any]])[0]["content"] as! [[String: Any]])[0]["cache_control"] == nil, "a typed result offers its tool without caching the tail")
    check(once["tools"] == nil && ((once["messages"] as! [[String: Any]])[0]["content"] as! [[String: Any]]).allSatisfy { $0["cache_control"] == nil }, "no tail breakpoint without tools")
    // One-request jobs write nothing to the cache; repeating jobs keep the system breakpoint (12 November).
    let plain = try ClaudeAPIRequest.body(model: apiModel, effort: "medium", system: single.system, content: [["type": "text", "text": "x"]], tools: round.tools, cacheTail: false, cacheSystem: false)
    let plainJSON = String(decoding: try JSONSerialization.data(withJSONObject: plain), as: UTF8.self)
    check((plain["system"] as! [[String: Any]])[0]["cache_control"] == nil && (plain["system"] as! [[String: Any]])[0]["text"] as? String == single.system && !plainJSON.contains("cache_control"), "a one-request job carries no cache breakpoint at all")
    check((typed["system"] as! [[String: Any]])[0]["cache_control"] != nil, "the system breakpoint stays by default")
    for purpose in AIRequestPurpose.allCases {
        check(ClaudeAPIRequest.cachesSystem(purpose) == [.conversation, .setup, .intentCheck, .mailSearch, .emailReview, .replyDraft].contains(purpose), "system cache policy: " + purpose.rawValue)
    }
    check((try? ClaudeAPIRequest.body(model: apiModel, effort: "max", system: "", content: [["type": "text", "text": "x"]], tools: [], cacheTail: false)) == nil, "unknown effort is refused")
    let bare = try ClaudeAPIRequest.body(model: apiModel, effort: "low", system: "", content: [["type": "text", "text": "x"]], tools: [], cacheTail: false)
    check(bare["system"] == nil, "an empty system prompt is omitted")

    let request = try ClaudeAPIRequest.request(key: key, body: body)
    check(request.url?.absoluteString == "https://api.anthropic.com/v1/messages" && request.httpMethod == "POST", "one fixed endpoint")
    check(request.value(forHTTPHeaderField: "x-api-key") == key && request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21", "key and version headers")
    check(request.value(forHTTPHeaderField: "Authorization") == nil && !String(decoding: request.httpBody!, as: UTF8.self).contains(key), "the key is only in its header")
}

private func streamChecks() throws {
    // Text, then one tool call whose JSON arrives in pieces; thinking and pings are ignored.
    var stream = ClaudeAPIStream()
    var shown = ""
    let lines = [
        "event: message_start", start, "",
        data(["type": "ping"]),
        data(["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": ""]]),
        data(["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "hidden"]]),
        data(["type": "content_block_stop", "index": 0]),
        data(["type": "content_block_start", "index": 1, "content_block": ["type": "text", "text": ""]]),
        data(["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": "Checking "]]),
        data(["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": "now."]]),
        data(["type": "content_block_stop", "index": 1]),
        data(["type": "content_block_start", "index": 2, "content_block": ["type": "tool_use", "id": "toolu_fictional1", "name": "read_calendar", "input": [:]]]),
        data(["type": "content_block_delta", "index": 2, "delta": ["type": "input_json_delta", "partial_json": "{\"start\":\"2026-11-13\","]]),
        data(["type": "content_block_delta", "index": 2, "delta": ["type": "input_json_delta", "partial_json": "\"end\":\"2026-11-14\"}"]]),
    ]
    for line in lines { if let delta = try stream.line(line) { shown += delta } }
    check(stream.toolUses.isEmpty && !stream.finished, "a tool call does not count before its block completes")
    for line in [data(["type": "content_block_stop", "index": 2]), data(["type": "message_delta", "delta": ["stop_reason": "tool_use"], "usage": ["output_tokens": 20]]), data(["type": "message_stop"])] { _ = try stream.line(line) }
    try stream.completed()
    check(shown == "Checking now." && stream.text == "Checking now." && !stream.text.contains("hidden"), "text deltas only")
    check(stream.toolUses.count == 1 && stream.toolUses[0].name == "read_calendar" && stream.toolUses[0].input["end"] as? String == "2026-11-14", "the completed tool call")
    check(stream.reportedTokens == AIReportedTokens(input: 115, output: 20, total: 135, cachedInput: 100, cacheWriteInput: 5), "usage adds cache reads and writes to input")
    check(try stream.line(data(["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": "late"]])) == nil && stream.text == "Checking now.", "nothing is accepted after the end")

    // The call maps back to 3PO's namespace with nullable keys filled.
    let definitions = try ClaudeCodeTranscript.definitions(namespace)
    let call = try ClaudeCodeTranscript.call(id: stream.toolUses[0].id, name: ClaudeCodeTranscript.toolPrefix + stream.toolUses[0].name, input: stream.toolUses[0].input, tools: definitions)
    check(call.namespace == "pa" && call.name == "read_calendar" && call.arguments.contains("\"calendar\":null"), "the call returns to the pa namespace")

    let text = [start, data(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]]), data(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Hello"]]), data(["type": "content_block_stop", "index": 0])]
    var plain = ClaudeAPIStream()
    for line in text + [data(["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 3]]), data(["type": "message_stop"])] { _ = try plain.line(line) }
    try plain.completed()
    check(plain.text == "Hello" && plain.toolUses.isEmpty, "a plain reply")

    expectFailure(.interrupted, text, "a response without message_stop is never accepted")
    expectFailure(.truncated, text + [data(["type": "message_delta", "delta": ["stop_reason": "max_tokens"], "usage": ["output_tokens": 3]])], "a cut-off reply fails")
    expectFailure(.refused, [start, data(["type": "message_delta", "delta": ["stop_reason": "refusal"], "usage": ["output_tokens": 0]])], "a refusal fails")
    expectFailure(.overloaded, text + [data(["type": "error", "error": ["type": "overloaded_error", "message": "Overloaded"]])], "a mid-stream error fails")
    expectFailure(.invalid, [start, "data: not json"], "malformed events fail")
    expectFailure(.invalid, [start, data(["type": "content_block_start", "index": 0, "content_block": ["type": "tool_use", "id": "toolu_x", "name": "read_calendar"]]),
                             data(["type": "content_block_delta", "index": 0, "delta": ["type": "input_json_delta", "partial_json": "{\"start\":"]]), data(["type": "content_block_stop", "index": 0])], "broken tool JSON fails")
    expectFailure(.invalid, text + [data(["type": "message_delta", "delta": ["stop_reason": "tool_use"], "usage": ["output_tokens": 3]]), data(["type": "message_stop"])], "a tool stop without a tool call fails")
    expectFailure(.oversized, [start, data(["type": "content_block_start", "index": 0, "content_block": ["type": "tool_use", "id": "toolu_x", "name": "read_calendar"]]),
                               data(["type": "content_block_delta", "index": 0, "delta": ["type": "input_json_delta", "partial_json": String(repeating: "a", count: 33_000)]])], "oversized tool input fails")
}

private func errorChecks() {
    func body(_ type: String, _ message: String) -> Data { Data(json(["type": "error", "error": ["type": type, "message": message]]).utf8) }
    check(ClaudeAPIRequest.classify(status: 400, body: body("invalid_request_error", "Your credit balance is too low to access the Anthropic API.")) == .creditsExhausted, "an empty balance pauses work")
    check(ClaudeAPIRequest.classify(status: 402, body: body("billing_error", "x")) == .creditsExhausted, "billing errors pause work")
    check(ClaudeAPIRequest.classify(status: 401, body: body("authentication_error", "invalid x-api-key")) == .keyRejected, "a rejected key")
    check(ClaudeAPIRequest.classify(status: 403, body: body("permission_error", "x")) == .notAllowed, "a key without permission")
    check(ClaudeAPIRequest.classify(status: 404, body: body("not_found_error", "model")) == .modelUnavailable, "an unknown model")
    check(ClaudeAPIRequest.classify(status: 429, body: body("rate_limit_error", "x")) == .rateLimited, "a rate limit is not an empty balance")
    check(ClaudeAPIRequest.classify(status: 529, body: body("overloaded_error", "x")) == .overloaded && ClaudeAPIRequest.classify(status: 500, body: Data()) == .overloaded, "server trouble")
    check(ClaudeAPIRequest.classify(status: 400, body: body("invalid_request_error", "bad")) == .failed && ClaudeAPIRequest.classify(status: 400, body: Data("<html>".utf8)) == .failed, "anything else is a plain failure")
    check(PAProvider.isUsageLimitError("This month's API credits are used up, so new AI requests are paused."), "the credits message is recognised as a usage stop")
}

private func pricingChecks() {
    let tokens = AIReportedTokens(input: 1_000_000, output: 100_000, total: 1_100_000, cachedInput: 400_000, cacheWriteInput: 200_000)
    // Sonnet 5.5: 400k plain at $2, 200k written at $2.50, 400k read at $0.10, 100k out at $10.
    let cost = ClaudeAPIPricing.cost(model: apiModel, tokens: tokens)!
    check(abs(cost - (0.8 + 0.5 + 0.04 + 1.0)) < 0.000_001, "a Sonnet call is priced by token kind")
    check(ClaudeAPIPricing.cost(model: PAProvider.claudeModelTag + "claude-sonnet-5-5", tokens: tokens) == nil && ClaudeAPIPricing.cost(model: "gpt-6.1-sol", tokens: tokens) == nil, "plan-paid calls have no API cost")
    check(ClaudeAPIPricing.cost(model: apiModel, tokens: nil) == nil && ClaudeAPIPricing.cost(model: PAProvider.claudeAPIModelTag + "claude-unknown-9", tokens: tokens) == nil, "unknown models and missing counts are left out")
    let records = [AIUsageRecord(registration: "fictional", model: apiModel, purpose: .conversation, started: .now, tokens: tokens),
                   AIUsageRecord(registration: "fictional", model: "gpt-6.1-sol", purpose: .conversation, started: .now, tokens: tokens),
                   AIUsageRecord(registration: "fictional", model: apiModel, purpose: .brief, started: .now)]
    check(abs(ClaudeAPIPricing.estimate(records) - cost) < 0.000_001, "the estimate sums only priced calls")
    check(Set(ClaudeAPIPricing.prices.keys.map { PAProvider.claudeAPIModelTag + $0 }) == Set(ClaudeAPIConnection_modelIDs), "every offered model has a price")
}
/// Mirrors `ClaudeAPIConnection.models`, which needs the app's usage store to compile here.
private let ClaudeAPIConnection_modelIDs = ["claude-sonnet-5-5", "claude-haiku-5-5", "claude-opus-5-5", "claude-fable-5-2"].map { PAProvider.claudeAPIModelTag + $0 }

@MainActor private func routerChecks() async throws {
    let suite = "missioncontrol-claude-api-checks-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let chatGPT = FictionalBackend(activeID: "fictional-account", selectedModel: "fictional-gpt")
    let plan = FictionalBackend(activeID: "", selectedModel: PAProvider.claudeModelTag + "claude-sonnet-5-5")
    let api = FictionalBackend(activeID: "", selectedModel: apiModel)
    api.modelCatalogue = [apiModel, PAProvider.claudeAPIModelTag + "claude-haiku-5-5"]

    let without = PAInferenceRouter(chatGPT: chatGPT, claude: plan, defaults: defaults)
    do { try without.select(.claudeAPI); fatalError("the API must be unavailable without its backend") }
    catch let error as PAInferenceRouteError { check(error == .providerUnavailable(.claudeAPI), "unavailable names the API") }

    let router = PAInferenceRouter(chatGPT: chatGPT, claude: plan, claudeAPI: api, defaults: defaults)
    try router.select(.claudeAPI)
    check(router.provider == .claudeAPI && router.activeID == "fictional-account" && router.selectedModel == apiModel, "selecting the API keeps the workspace registration")
    check(PAInferenceRouter(chatGPT: chatGPT, claude: plan, claudeAPI: api, defaults: defaults).provider == .claudeAPI, "the choice survives reopening")
    check(PAInferenceRouter(chatGPT: chatGPT, claude: plan, defaults: defaults).provider == .chatGPT, "a stored API choice is ignored when its backend is missing")

    // Each captured model keeps its own provider.
    _ = try await router.toolResponse(input: [], instructions: "", tools: [], model: apiModel, purpose: .conversation) { _ in }
    _ = try await router.toolResponse(input: [], instructions: "", tools: [], model: plan.selectedModel, purpose: .conversation) { _ in }
    _ = try await router.streamResponse(input: [], instructions: "", model: nil, effort: "low", purpose: .intentCheck) { _ in }
    check(api.models.count == 2 && api.models[0] == apiModel && api.models[1] == nil && plan.models.count == 1 && chatGPT.models.isEmpty, "requests reach the provider of their model")

    // Per-job model picks are kept per provider.
    let haiku = PAProvider.claudeAPIModelTag + "claude-haiku-5-5"
    check(router.chores.setModel(haiku, for: .background, provider: .claudeAPI), "an API pick is saved")
    check(!router.chores.setModel(plan.selectedModel, for: .background, provider: .claudeAPI), "a plan model is refused for the API")
    check(router.choice(for: .brief).model == haiku && router.choice(for: .conversation).model == apiModel, "the pick applies to its group only")
    try router.select(.claudeCode)
    check(router.choice(for: .brief).model == plan.selectedModel && router.activeID == "fictional-account", "switching to the plan route leaves the API pick behind and keeps the registration")
    api.busy = true; check(router.busy, "busy covers the API backend"); api.busy = false
    api.usagePaused = true; check(!router.usagePaused, "a paused API does not pause the selected plan route"); try router.select(.claudeAPI); check(router.usagePaused, "paused follows the selection")
}

@main struct Checks {
    @MainActor static func main() async throws {
        try requestChecks()
        try streamChecks()
        errorChecks()
        pricingChecks()
        try await routerChecks()
        print("Claude API checks passed")
    }
}
