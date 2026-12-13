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
    // Settings live at a path in this run's temporary folder: a bare suite name leaves a file in ~/Library/Preferences that removePersistentDomain empties but never deletes.
    let suite = FileManager.default.temporaryDirectory.appendingPathComponent("missioncontrol-claude-api-checks-" + UUID().uuidString).path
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

/// The shape of a context-page result: one anyOf branch per fictional page, as `ContextConsolidationRules.tools` builds it.
private func pageSchema(_ index: Int) -> [String: Any] {
    ["type": "object", "properties": [
        "id": ["type": "string", "enum": ["page_\(index)"]],
        "synopsis": ["type": "string", "maxLength": 300],
        "markdown": ["type": "string", "minLength": 1, "maxLength": 4500],
        "evidence": ["type": "array", "minItems": 1, "maxItems": 32, "items": ["type": "string", "enum": (0..<50).map { "passage_\(index)_\($0)" }]],
        "purposeQuestion": ["type": ["string", "null"], "maxLength": 300]],
     "required": ["id", "synopsis", "markdown", "evidence", "purposeQuestion"], "additionalProperties": false]
}
private let pagesSchema: [String: Any] = ["type": "object", "properties": ["pages": ["type": "array", "minItems": 2, "maxItems": 2, "items": ["anyOf": [pageSchema(0), pageSchema(1)]]]],
                                          "required": ["pages"], "additionalProperties": false]
private func page(_ index: Int, evidence: Int = 3) -> [String: Any] {
    ["id": "page_\(index)", "synopsis": "Fictional optics notes", "markdown": "The fictional bench test moved to Friday.",
     "evidence": (0..<evidence).map { "passage_\(index)_\($0)" }, "purposeQuestion": NSNull()]
}
private func pages(_ rows: [[String: Any]]) -> [String: Any] { ["pages": rows] }

private func schemaChecks() {
    func violations(_ value: Any, _ schema: [String: Any] = pagesSchema, limit: Int = TypedResultSchemaCheck.defaultLimit) -> [String] {
        TypedResultSchemaCheck.violations(value, schema: schema, limit: limit)
    }
    check(violations(pages([page(0), page(1)])).isEmpty, "a valid result passes")
    check(violations(pages([page(0, evidence: 32), page(1)])).isEmpty, "exactly the maximum passes")
    // The failure behind 65 of 157 context-page jobs on the API (16 Nov to 10 Dec).
    check(violations(pages([page(0, evidence: 41), page(1)])) == ["pages[0].evidence has 41 items; at most 32 are allowed"], "maxItems names the path and bound")
    check(violations(pages([page(0), page(1, evidence: 33)])) == ["pages[1].evidence has 33 items; at most 32 are allowed"], "the closest anyOf branch is reported at its own index")
    check(violations(pages([page(0)])) == ["pages has 1 item; at least 2 are required"], "minItems")
    var empty = page(0); empty["evidence"] = [String]()
    check(violations(pages([empty, page(1)])) == ["pages[0].evidence has 0 items; at least 1 is required"], "minItems of one")

    // Characters as the decoders count them (`String.count`), not UTF-8 bytes.
    var wide = page(0); wide["synopsis"] = String(repeating: "🧑🏽‍🔬", count: 300)
    check(violations(pages([wide, page(1)])).isEmpty, "300 composed characters fit a 300-character bound")
    wide["synopsis"] = String(repeating: "研", count: 301)
    check(violations(pages([wide, page(1)])) == ["pages[0].synopsis has 301 characters; at most 300 are allowed"], "maxLength counts characters")
    var blank = page(0); blank["markdown"] = ""
    check(violations(pages([blank, page(1)])) == ["pages[0].markdown has 0 characters; at least 1 is required"], "minLength")

    var missing = page(0); missing.removeValue(forKey: "markdown")
    check(violations(pages([missing, page(1)])) == ["pages[0] is missing required field \"markdown\""], "required")
    var omittedNull = page(0); omittedNull.removeValue(forKey: "purposeQuestion")
    check(violations(pages([omittedNull, page(1)])).isEmpty, "an omitted nullable key counts as null, as fill treats it")
    var extra = page(0); extra["notes"] = "fictional"
    check(violations(pages([extra, page(1)])) == ["pages[0] has unexpected field \"notes\""], "additionalProperties false")
    var foreign = page(0); foreign["evidence"] = ["passage_0_0", "passage_1_4"]
    check(violations(pages([foreign, page(1)])) == ["pages[0].evidence[1] is not one of the allowed values"], "enum, without echoing the value")
    var wrongType = page(0); wrongType["synopsis"] = 7
    check(violations(pages([wrongType, page(1)])) == ["pages[0].synopsis must be string, not number"], "type")
    var question = page(0); question["purposeQuestion"] = true
    check(violations(pages([question, page(1)])) == ["pages[0].purposeQuestion must be string or null, not boolean"], "a list of types")
    check(violations(["pages": [page(0), page(1)], "extra": 1]) == ["the result has unexpected field \"extra\""], "root path")
    check(TypedResultSchemaCheck.violations(arguments: "[]", schema: pagesSchema) == ["the result must be object, not array"], "a non-object result")
    check(TypedResultSchemaCheck.violations(arguments: "{\"pages\":", schema: pagesSchema) == ["the result is not valid JSON"], "unparseable arguments")
    var many = page(0, evidence: 40); many["synopsis"] = String(repeating: "x", count: 400); many["notes"] = 1; many.removeValue(forKey: "markdown")
    check(violations(pages([many, page(1, evidence: 40)])).count == 5 && violations(pages([many, page(1, evidence: 40)]), limit: 2).count == 2, "only the first few problems")

    // $ref into $defs, nullable anyOf, pattern, boolean enum, integer and maxItems zero, as ProactiveResultRules builds them.
    let review: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["kind", "calendarID", "newDate", "hasTime", "count", "handled"],
        "$defs": ["kinds": ["type": ["string"], "enum": ["calendar", "reminder"]], "calendars": ["type": ["string"], "enum": ["cal_0"]]],
        "properties": ["kind": ["$ref": "#/$defs/kinds"], "calendarID": ["anyOf": [["$ref": "#/$defs/calendars"], ["type": "null"]]],
                       "newDate": ["type": ["string"], "maxLength": 40, "pattern": #"^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$"#],
                       "hasTime": ["type": "boolean", "enum": [false]], "count": ["type": ["integer", "null"]], "handled": ["type": "array", "maxItems": 0, "items": ["type": "string"]]]]
    let valid: [String: Any] = ["kind": "reminder", "calendarID": NSNull(), "newDate": "2026-12-13", "hasTime": false, "count": 2, "handled": [String]()]
    check(violations(valid, review).isEmpty, "a valid review row passes")
    var omitted = valid; omitted.removeValue(forKey: "calendarID")
    check(violations(omitted, review).isEmpty, "a key that may be null through anyOf may be omitted")
    func with(_ key: String, _ value: Any) -> [String: Any] { var row = valid; row[key] = value; return row }
    check(violations(with("kind", "event"), review) == ["kind is not one of the allowed values"], "a $ref enum")
    check(violations(with("calendarID", "cal_9"), review) == ["calendarID is not one of the allowed values"], "the closest anyOf branch")
    check(violations(with("calendarID", "cal_0"), review).isEmpty, "an anyOf branch that fits")
    check(violations(with("newDate", "13/12/2026"), review).first?.hasPrefix("newDate does not match the required format ^") == true, "pattern")
    check(violations(with("hasTime", true), review) == ["hasTime is not one of the allowed values"] && violations(with("hasTime", 0), review) == ["hasTime must be boolean, not number"], "booleans are not numbers")
    check(violations(with("count", 2.5), review) == ["count must be integer or null, not number"] && violations(with("count", NSNull()), review).isEmpty, "integer")
    check(violations(with("handled", ["fictional"]), review) == ["handled has 1 item; none are allowed"], "maxItems zero")
    check(violations(try! JSONSerialization.jsonObject(with: Data(json(valid).utf8)), review).isEmpty, "parsed JSON values compare like Swift literals")

    // Keywords outside the subset are ignored, never rejected.
    let unknown: [String: Any] = ["type": "object", "properties": ["email": ["type": "string", "format": "email", "x-fictional": true], "score": ["type": "number", "minimum": 10], "tags": ["type": "array", "uniqueItems": true, "items": ["type": "string"]]],
                                  "minProperties": 9, "not": ["type": "object"]]
    check(violations(["email": "not an address", "score": 1, "tags": ["a", "a"]], unknown).isEmpty, "unknown keywords are ignored")
    let booleanProperty: [String: Any] = ["type": "object", "properties": ["flag": true], "additionalProperties": false]
    check(violations(["flag": "anything"], booleanProperty).isEmpty && violations(["other": 1], booleanProperty) == ["the result has unexpected field \"other\""], "a listed key with a boolean schema is never unexpected")
}

private let typedTools: [[String: Any]] = [["type": "namespace", "name": "pa", "description": "Fictional", "tools": [
    ["type": "function", "name": "prepare_fictional_pages", "description": "Return fictional pages.", "strict": true, "parameters": pagesSchema]]]]

@MainActor private func correctionChecks() async throws {
    let tool = try ClaudeCodeTranscript.typedTool(typedTools)
    let definitions = try ClaudeCodeTranscript.definitions(typedTools)
    let original: [[String: Any]] = [["role": "user", "content": "Fictional records for two pages."]]
    var counter = 0
    // Built exactly as `ClaudeAPIConnection.perform` builds a typed response, including `fill`.
    func response(_ arguments: [String: Any]) throws -> PAResponse {
        counter += 1
        let call = try ClaudeCodeTranscript.call(id: "toolu_fictional\(counter)", name: ClaudeCodeTranscript.toolPrefix + tool.name, input: arguments, tools: definitions)
        return .init(text: "", output: ClaudeCodeTranscript.output(text: "", calls: [call]), calls: [call])
    }
    final class Requests { var inputs: [[[String: Any]]] = []; var replies: [PAResponse] = [] }
    func run(_ replies: [PAResponse], _ requests: Requests) async throws -> PAResponse {
        requests.replies = replies
        return try await ClaudeAPITypedCorrection.run(input: original, tool: tool) { input in
            requests.inputs.append(input)
            return requests.replies.removeFirst()
        }
    }
    let good = try response(pages([page(0), page(1)]))
    let broken = try response(pages([page(0, evidence: 41), page(1)]))

    // A valid first answer: no extra request, returned untouched.
    let once = Requests()
    let kept = try await run([good], once)
    check(once.inputs.count == 1 && kept.calls[0].id == good.calls[0].id && kept.calls[0].arguments == good.calls[0].arguments, "a valid answer makes no correction request")
    // Claude omitted a nullable key; the call `fill`s it, so the app's decoded text is valid.
    var omitted = pages([page(0), page(1)])
    var rows = omitted["pages"] as! [[String: Any]]; rows[0].removeValue(forKey: "purposeQuestion"); omitted["pages"] = rows
    let lenient = Requests()
    _ = try await run([try response(omitted)], lenient)
    check(lenient.inputs.count == 1, "an omitted nullable key is not a reason to correct")

    // A broken answer gets one correction that shows its call and the problems, as a tool round does.
    let fixed = try response(pages([page(0, evidence: 32), page(1)]))
    let corrected = Requests()
    let result = try await run([broken, fixed], corrected)
    check(corrected.inputs.count == 2 && result.calls[0].id == fixed.calls[0].id, "one correction, whose answer is used")
    let second = corrected.inputs[1]
    check(second.count == 3 && second[0]["content"] as? String == "Fictional records for two pages.", "the correction resends the original input first")
    check(second[1]["type"] as? String == "function_call" && second[1]["call_id"] as? String == broken.calls[0].id && second[1]["arguments"] as? String == broken.calls[0].arguments, "then the broken call as the app decoded it")
    let output = second[2]["output"] as? String ?? ""
    let error = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any] ?? [:]
    check(second[2]["type"] as? String == "function_call_output" && second[2]["call_id"] as? String == broken.calls[0].id, "then a tool result for that call")
    check(error["violations"] as? [String] == ["pages[0].evidence has 41 items; at most 32 are allowed"] && error["stage"] as? String == "result_schema"
          && (error["instruction"] as? String)?.contains("Call prepare_fictional_pages again exactly once with the complete corrected result") == true, "the tool error lists each problem and asks for the whole result once")
    // Rendered the way the API path sends every round: one user message with tagged blocks.
    let rendered = try ClaudeCodeTranscript.request(input: second, instructions: "Fictional job instructions.", tools: typedTools)
    let blocks = (rendered.message["message"] as! [String: Any])["content"] as! [[String: Any]]
    let texts = blocks.compactMap { $0["text"] as? String }
    check(rendered.system.hasPrefix("Fictional job instructions.") && rendered.system.contains(ClaudeCodeTranscript.transcriptGuide), "the correction is a transcript round")
    check(texts.count == 3 && texts[0].hasPrefix("<human>Fictional records") && texts[1].hasPrefix("<tool_call id=\"\(broken.calls[0].id)\" name=\"prepare_fictional_pages\">")
          && texts[2].hasPrefix("<tool_result id=\"\(broken.calls[0].id)\">") && texts[2].contains("at most 32 are allowed"), "call and tool error are rendered like a chat tool round")
    let body = try ClaudeAPIRequest.body(model: apiModel, effort: "medium", system: rendered.system, content: blocks, tools: rendered.tools, cacheTail: false)
    let messages = String(decoding: try JSONSerialization.data(withJSONObject: body["messages"]!), as: UTF8.self)
    check((body["tools"] as? [[String: Any]])?.count == 1 && !messages.contains("cache_control"), "the correction offers the same one tool and caches no tail")

    // A second broken answer goes to the job's own decoding (which rejects only the broken page); never a third request.
    let twice = Requests()
    let stillBroken = try response(pages([page(0, evidence: 40), page(1)]))
    let judged = try await run([broken, stillBroken], twice)
    check(judged.calls.first?.id == stillBroken.calls.first?.id, "a twice-broken answer is returned for the job to judge, not thrown")
    check(ClaudeAPITypedCorrection.violations(judged, tool: tool) == ["pages[0].evidence has 40 items; at most 32 are allowed"], "it still breaks the same bound")
    check(twice.inputs.count == 2, "no third attempt")

    // The heartbeat allowance: claimed once before the correction; a refused claim skips it.
    var claims = 0
    let allowed = Requests()
    _ = try await PAInferenceAllowance.$claim.withValue({ claims += 1 }) { try await run([broken, fixed], allowed) }
    check(claims == 1 && allowed.inputs.count == 2, "a heartbeat correction claims one call first")
    let exhausted = Requests()
    let unchanged = try await PAInferenceAllowance.$claim.withValue({ claims += 1; throw ClaudeAPIStream.Failure.failed }) { try await run([broken, fixed], exhausted) }
    check(claims == 2 && exhausted.inputs.count == 1 && unchanged.calls[0].arguments == broken.calls[0].arguments, "no allowance: no correction, and the first answer goes back for the job to judge as before")
    let noValid = Requests()
    _ = try? await PAInferenceAllowance.$claim.withValue({ claims += 1 }) { try await run([broken, broken], noValid) }
    check(claims == 3 && noValid.inputs.count == 2, "a failed correction claims once and stops")
    let valid = Requests()
    _ = try await PAInferenceAllowance.$claim.withValue({ claims += 1 }) { try await run([good], valid) }
    check(claims == 3 && valid.inputs.count == 1, "a valid answer claims nothing extra")
    final class Count { var value = 0 }
    let stoppedClaims = Count(), stopped = Requests()
    let stoppedJob = Task { @MainActor in
        try await PAInferenceAllowance.$claim.withValue({ stoppedClaims.value += 1 }) { try await run([broken, fixed], stopped) }
    }
    stoppedJob.cancel()
    let stoppedResult = await stoppedJob.result
    check(stoppedClaims.value == 0 && stopped.inputs.count == 1 && (try? stoppedResult.get()) == nil, "a stopped job spends no allowance and sends no correction")
    check(PAInferenceAllowance.claim == nil, "outside a heartbeat there is no claim hook")
}

@main struct Checks {
    @MainActor static func main() async throws {
        try requestChecks()
        try streamChecks()
        errorChecks()
        pricingChecks()
        schemaChecks()
        try await correctionChecks()
        try await routerChecks()
        print("Claude API checks passed")
    }
}
