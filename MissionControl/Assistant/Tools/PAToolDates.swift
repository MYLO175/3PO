import Foundation

/// ISO dates for tool outputs whose saved records encode dates another way (13 December: read_attention's
/// Review acknowledgements carried only Apple reference-date seconds). Adds one field; the record's own
/// fields stay exactly as they were, so nothing reading them changes.
enum PAToolDates {
    static func objects<T: Encodable>(_ values: [T], adding key: String, date: (T) -> Date?) throws -> [[String: Any]] {
        try values.map { value in
            var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
            if let date = date(value) { object[key] = DateRules.localTimestamp(date) }
            return object
        }
    }
}
