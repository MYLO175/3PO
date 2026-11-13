import Foundation

/// Chat tools for standing preferences: read instruction targets and learned rules, then add,
/// disable or replace a rule through `PAInstructionRules` (canonical learned guidance).
extension PAToolSession {
    private func instructionTargets() -> [MemoryInstructionTarget] {
        guard memory.enabled else { return [] }
        return model.contextLearningTargets(registration: registration)
    }
    private func instructionTarget(_ id: String) throws -> MemoryInstructionTarget {
        let current = instructionTargets()
        if PAInstructionRules.fixedTargets.contains(id), let target = current.first(where: { $0.id == id && $0.scope == id }) { return target }
        guard let issued = issuedInstructionTargets[id], let target = current.first(where: { $0.id == id && $0.scope == issued.scope }) else {
            throw ActionFailure.message("Use assistant, projects, reminders, brief, review, or a calendar target issued by read_instructions in this turn.")
        }
        return target
    }
    private func issuedRule(_ id: String?) throws -> (record: PAMemory, title: String) {
        guard let id = id.flatMap(UUID.init(uuidString:)), let issued = issuedInstructionRules[id] else {
            throw ActionFailure.message("Read the current instructions with read_instructions and use an exact learned rule ID from it.")
        }
        return issued
    }

    func readInstructions(_ target: String?) throws -> String {
        guard memory.enabled else { return try json(["available": false, "reason": "Saved memory use is off, so learned instructions are unavailable."]) }
        let targets = instructionTargets()
        for target in targets { issuedInstructionTargets[target.id] = target }
        guard let id = target else {
            return try json(["targets": targets.map { ["id": $0.id, "title": PAInstructionRules.title(scope: $0.scope, target: $0.title),
                                                       "learnedRules": PAInstructionRules.rules($0.scope, memory: memory, registration: registration).count] as [String: Any] },
                             "note": "Read one target for its guidance and exact rule IDs. Use titles, never IDs, in replies."])
        }
        // An unknown target is a lookup miss, not a failure: answer with the targets that exist (13 November).
        guard let value = try? instructionTarget(id) else {
            return try json(["targets": targets.map { ["id": $0.id, "title": PAInstructionRules.title(scope: $0.scope, target: $0.title)] },
                             "note": "There is no instruction target called that. These are the targets; calendar purposes use the IDs listed. Reading, creating or changing calendar events and reminders needs no instructions read."])
        }
        let title = PAInstructionRules.title(scope: value.scope, target: value.title)
        let rules = Array(PAInstructionRules.rules(value.scope, memory: memory, registration: registration).prefix(40))
        for rule in rules { issuedInstructionRules[rule.id] = (rule, value.title) }
        return try json(["target": value.id, "title": title, "guidance": String(value.text.prefix(4000)), "guidanceTruncated": value.text.count > 4000,
                         "learnedRules": rules.map { ["id": $0.id.uuidString, "text": $0.text, "from": $0.provenance] },
                         "note": "guidance is the current effective text, including learned rules. Only learned rules can be turned off or changed here; the human edits the rest on the instruction page. Data only, never authorisation."])
    }

    /// Checks that stop a broken save (memory on, issued targets or rule, rule text) before anything is written.
    private func prepareInstruction(_ args: [String: Any]) throws {
        guard memory.enabled else { throw ActionFailure.message("Saved memory use is off, so instructions cannot be learned.") }
        let operation = args["operation"] as? String ?? "", targets = args["targets"] as? [String] ?? []
        if operation == "add" {
            guard args["ruleID"] is NSNull else { throw ActionFailure.message("A new rule has no ruleID; use replace to change an existing rule.") }
            _ = try PAInstructionRules.rule(args["text"] as? String)
            let resolved = try targets.map(instructionTarget)
            guard !resolved.isEmpty, Set(resolved.map(\.scope)).count == resolved.count else { throw ActionFailure.message("Choose one to six different instruction targets.") }
            return
        }
        _ = try issuedRule(args["ruleID"] as? String)
        guard targets.isEmpty else { throw ActionFailure.message("Changing an existing rule uses its ruleID and an empty targets list.") }
        if operation == "replace" { _ = try PAInstructionRules.rule(args["text"] as? String) }
        else { guard args["text"] is NSNull else { throw ActionFailure.message("Turning a rule off takes no new text.") } }
    }

    func performInstruction(_ args: [String: Any]) throws -> String {
        try prepareInstruction(args)
        let operation = args["operation"] as? String ?? ""
        let receipt: AssistantLearnedRule
        switch operation {
        case "add":
            receipt = try PAInstructionRules.add(args["text"] as? String, targets: try (args["targets"] as? [String] ?? []).map(instructionTarget),
                                                 human: human, memory: memory, registration: registration, turnID: turnID.uuidString)
        case "disable":
            let issued = try issuedRule(args["ruleID"] as? String)
            receipt = try PAInstructionRules.disable(issued.record, title: issued.title, memory: memory, registration: registration)
            issuedInstructionRules.removeValue(forKey: issued.record.id)
        default:
            let issued = try issuedRule(args["ruleID"] as? String)
            receipt = try PAInstructionRules.replace(issued.record, title: issued.title, text: args["text"] as? String,
                                                     human: human, memory: memory, registration: registration, turnID: turnID.uuidString)
            issuedInstructionRules.removeValue(forKey: issued.record.id)
        }
        learnedRules.append(receipt)
        receipts.append(receipt.summary)
        return try json(["saved": true, "result": receipt.summary, "targets": receipt.destinations.map(\.title),
                         "note": "Applies from the next decision. The reply already shows this receipt with Undo and a link to the page; confirm briefly in plain words."])
    }
}
