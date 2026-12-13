import Foundation

/// Checks one typed tool result against the JSON-schema subset 3PO's typed tools use
/// (13 December). Claude Code's `--json-schema` enforces these bounds; the Claude API does
/// not, so its provider asks for one correction when this finds a problem.
///
/// Supported: `type` (one name or a list, including "null"), `properties`, `required`,
/// `additionalProperties` (false or a schema), `items`, `enum`, `anyOf`, `minItems`/`maxItems`,
/// `minLength`/`maxLength`, `pattern` and local `$ref` (`#/$defs/…`). Anything else is ignored,
/// never rejected. String length is `String.count`, as the app's decoders measure it.
///
/// Never stricter than 3PO's own leniency: an omitted key the schema lets be null counts as
/// null (`ClaudeCodeTranscript.fill` adds those), and null passes an `enum` whose `type` allows it.
/// Messages carry a JSON path and bounds but never a returned value, so no source alias reaches
/// an error the person sees.
enum TypedResultSchemaCheck {
    static let defaultLimit = 5
    /// How many problems an `anyOf` branch may report while the closest branch is chosen.
    private static let branchCap = 50
    private static let depthLimit = 48

    /// The first `limit` problems with a decoded tool input, as short lines such as
    /// `pages[0].evidence has 41 items; at most 32 are allowed`. Empty means it fits.
    static func violations(_ value: Any, schema: [String: Any], limit: Int = defaultLimit) -> [String] {
        guard limit > 0 else { return [] }
        return Array(check(value, schema, root: schema, path: "", depth: 0, cap: limit).prefix(limit))
    }

    /// The same check for a call's JSON arguments. Text that isn't a JSON object reports one problem.
    static func violations(arguments: String, schema: [String: Any], limit: Int = defaultLimit) -> [String] {
        guard let value = try? JSONSerialization.jsonObject(with: Data(arguments.utf8), options: [.fragmentsAllowed]) else {
            return ["the result is not valid JSON"]
        }
        return violations(value, schema: schema, limit: limit)
    }

    private static func check(_ value: Any, _ schema: [String: Any], root: [String: Any], path: String, depth: Int, cap: Int) -> [String] {
        guard depth <= depthLimit, cap > 0 else { return [] }
        var found: [String] = []
        func add(_ line: String) { if found.count < cap { found.append(line) } }
        func addAll(_ lines: [String]) { for line in lines { add(line) } }
        let name = path.isEmpty ? "the result" : path

        if let reference = schema["$ref"] as? String, let target = resolve(reference, root: root) {
            addAll(check(value, target, root: root, path: path, depth: depth + 1, cap: cap))
        }

        let kind = Kind(value)
        let types = typeNames(schema["type"])
        if let types, !types.contains(where: { kind.matches($0) }) {
            add("\(name) must be \(types.joined(separator: " or ")), not \(kind.name)")
            return found
        }

        if let choices = schema["enum"] as? [Any], !(kind == .null && types?.contains("null") == true),
           !choices.contains(where: { Kind.equal($0, value) }) {
            add("\(name) is not one of the allowed values")
        }

        switch value {
        case let text as String:
            let length = text.count
            if let minimum = integer(schema["minLength"]), length < minimum {
                add("\(name) has \(count(length, "character")); at least \(minimum) \(minimum == 1 ? "is" : "are") required")
            }
            if let maximum = integer(schema["maxLength"]), length > maximum {
                add("\(name) has \(count(length, "character")); \(maximum == 0 ? "it must be empty" : "at most \(maximum) \(maximum == 1 ? "is" : "are") allowed")")
            }
            if let pattern = schema["pattern"] as? String, let expression = try? NSRegularExpression(pattern: pattern),
               expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil {
                add("\(name) does not match the required format" + (pattern.count <= 120 ? " \(pattern)" : ""))
            }
        case let list as [Any]:
            if let minimum = integer(schema["minItems"]), list.count < minimum {
                add("\(name) has \(count(list.count, "item")); at least \(minimum) \(minimum == 1 ? "is" : "are") required")
            }
            if let maximum = integer(schema["maxItems"]), list.count > maximum {
                add("\(name) has \(count(list.count, "item")); \(maximum == 0 ? "none are allowed" : "at most \(maximum) \(maximum == 1 ? "is" : "are") allowed")")
            }
            if let items = schema["items"] as? [String: Any] {
                for (index, element) in list.enumerated() where found.count < cap {
                    addAll(check(element, items, root: root, path: "\(path)[\(index)]", depth: depth + 1, cap: cap - found.count))
                }
            }
        case let object as [String: Any]:
            let properties = schema["properties"] as? [String: Any] ?? [:]
            for key in (schema["required"] as? [String] ?? []) where object[key] == nil {
                if let property = properties[key] as? [String: Any], allowsNull(property, root: root, depth: depth) { continue }
                add("\(name) is missing required field \"\(short(key))\"")
            }
            for key in object.keys.sorted() where found.count < cap {
                let child = path.isEmpty ? key : path + "." + key
                if let property = properties[key] as? [String: Any] {
                    addAll(check(object[key]!, property, root: root, path: child, depth: depth + 1, cap: cap - found.count))
                } else if properties[key] != nil {
                    continue // A listed key with a boolean or unknown schema form is allowed, never unexpected.
                } else if schema["additionalProperties"] as? Bool == false {
                    add("\(name) has unexpected field \"\(short(key))\"")
                } else if let extra = schema["additionalProperties"] as? [String: Any] {
                    addAll(check(object[key]!, extra, root: root, path: child, depth: depth + 1, cap: cap - found.count))
                }
            }
        default: break
        }

        // Valid when any branch fits; otherwise report the branch that came closest.
        if let branches = schema["anyOf"] as? [[String: Any]], !branches.isEmpty, found.count < cap {
            var closest: [String]?
            for branch in branches {
                let problems = check(value, branch, root: root, path: path, depth: depth + 1, cap: branchCap)
                if problems.isEmpty { closest = nil; break }
                if closest == nil || problems.count < closest!.count { closest = problems }
            }
            if let closest { addAll(closest) }
        }
        return found
    }

    /// Only local references into the tool's own schema; anything else is ignored.
    private static func resolve(_ reference: String, root: [String: Any]) -> [String: Any]? {
        guard reference.hasPrefix("#/") else { return reference == "#" ? root : nil }
        var current: Any = root
        for part in reference.dropFirst(2).split(separator: "/", omittingEmptySubsequences: false) {
            let key = part.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
            guard let object = current as? [String: Any], let next = object[key] else { return nil }
            current = next
        }
        return current as? [String: Any]
    }

    /// Whether an omitted key would be accepted as null, as `ClaudeCodeTranscript.fill` treats it.
    private static func allowsNull(_ schema: [String: Any], root: [String: Any], depth: Int) -> Bool {
        guard depth <= depthLimit else { return false }
        if typeNames(schema["type"])?.contains("null") == true { return true }
        if let reference = schema["$ref"] as? String, let target = resolve(reference, root: root), allowsNull(target, root: root, depth: depth + 1) { return true }
        if let branches = schema["anyOf"] as? [[String: Any]], branches.contains(where: { allowsNull($0, root: root, depth: depth + 1) }) { return true }
        return false
    }

    private static func typeNames(_ value: Any?) -> [String]? {
        if let name = value as? String { return [name] }
        if let names = value as? [Any] { let strings = names.compactMap { $0 as? String }; return strings.isEmpty ? nil : strings }
        return nil
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue >= 0 else { return nil }
        return number.intValue
    }

    private static func count(_ value: Int, _ noun: String) -> String { "\(value) \(noun)\(value == 1 ? "" : "s")" }
    private static func short(_ key: String) -> String { key.count <= 40 ? key : String(key.prefix(40)) + "…" }

    /// A JSON value's kind. Booleans and numbers are told apart, as JSON does.
    private enum Kind: Equatable {
        case null, boolean, integer, number, string, array, object, other

        init(_ value: Any) {
            switch value {
            case is NSNull: self = .null
            case is String: self = .string
            case let number as NSNumber:
                if CFGetTypeID(number) == CFBooleanGetTypeID() { self = .boolean }
                else { let double = number.doubleValue; self = double.isFinite && double.rounded() == double ? .integer : .number }
            case is [Any]: self = .array
            case is [String: Any]: self = .object
            default: self = .other
            }
        }

        var name: String {
            switch self {
            case .null: "null"
            case .boolean: "boolean"
            case .integer, .number: "number"
            case .string: "string"
            case .array: "array"
            case .object: "object"
            case .other: "an unsupported value"
            }
        }

        func matches(_ type: String) -> Bool {
            switch type {
            case "null": self == .null
            case "boolean": self == .boolean
            case "integer": self == .integer
            case "number": self == .integer || self == .number
            case "string": self == .string
            case "array": self == .array
            case "object": self == .object
            default: true
            }
        }

        /// JSON equality for `enum`: strings, booleans, numbers and null, compared by kind.
        static func equal(_ left: Any, _ right: Any) -> Bool {
            let kinds = (Kind(left), Kind(right))
            switch kinds {
            case (.null, .null): return true
            case (.string, .string): return (left as? String) == (right as? String)
            case (.boolean, .boolean): return (left as? NSNumber)?.boolValue == (right as? NSNumber)?.boolValue
            case (.integer, .integer), (.integer, .number), (.number, .integer), (.number, .number):
                return (left as? NSNumber)?.doubleValue == (right as? NSNumber)?.doubleValue
            default: return false
            }
        }
    }
}
