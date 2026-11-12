import Foundation

/// Exact threading evidence for one email, read with its body: reply chain (In-Reply-To,
/// References), an Outlook conversation index, and a calendar invite's UID. Parsed locally
/// from Mail's raw header text and, when the email carries an invite, its calendar part.
/// Nothing here is inferred: absent or unreadable headers simply give no evidence.
struct MailThreadHeaders: Codable, Equatable, Sendable {
    /// Normalised Message-IDs this email replies to (In-Reply-To).
    var inReplyTo: [String] = []
    /// Normalised Message-IDs of the thread so far (References), last 30 kept.
    var references: [String] = []
    /// Outlook/Exchange `Thread-Index` conversation root (first 22 bytes, hex).
    var conversationIndex: String? = nil
    /// Calendar invite UID (lowercased), with the method and sequence when present.
    var calendarUID: String? = nil
    var calendarMethod: String? = nil
    var calendarSequence: Int? = nil

    static let empty = MailThreadHeaders()
    static let referenceLimit = 30
    static let headerLimit = 32_768
    static let calendarLimit = 32_768

    var isEmpty: Bool { inReplyTo.isEmpty && references.isEmpty && conversationIndex == nil && calendarUID == nil }

    /// Every exact key that can tie this email to others in a thread (its own ID is added by the caller).
    var threadKeys: [String] {
        var seen = Set<String>(), keys: [String] = []
        for id in inReplyTo + references where seen.insert(id).inserted { keys.append(id) }
        if let conversationIndex { keys.append("conversation:" + conversationIndex) }
        return keys
    }

    /// `<abc@host>` → `abc@host`, lowercased, without whitespace. Empty for junk.
    static func normalizedID(_ value: String) -> String {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<") { text.removeFirst() }
        if text.hasSuffix(">") { text.removeLast() }
        text = text.filter { !$0.isWhitespace }.lowercased()
        guard text.count >= 3, text.count <= 300, text.contains("@") else { return "" }
        return text
    }

    /// All `<...>` tokens in a header value, normalised, in order, without duplicates.
    static func messageIDs(_ value: String) -> [String] {
        var result: [String] = [], seen = Set<String>()
        var rest = Substring(value)
        while let open = rest.firstIndex(of: "<") {
            guard let close = rest[open...].firstIndex(of: ">") else { break }
            let id = normalizedID(String(rest[open...close]))
            if !id.isEmpty, seen.insert(id).inserted { result.append(id) }
            rest = rest[rest.index(after: close)...]
        }
        if result.isEmpty {
            // Some senders omit the angle brackets on a single ID.
            let id = normalizedID(value)
            if !id.isEmpty, !value.contains(" ") { result.append(id) }
        }
        return result
    }

    /// Unfolded header fields (RFC 5322 continuation lines), names lowercased. Later duplicates are kept in order.
    static func fields(_ raw: String) -> [(String, String)] {
        var fields: [(String, String)] = []
        for line in raw.prefix(headerLimit).replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty { break } // end of the header block
            if let first = line.first, first == " " || first == "\t", !fields.isEmpty {
                fields[fields.count - 1].1 += " " + line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                fields.append((line[..<colon].trimmingCharacters(in: .whitespaces).lowercased(), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
            }
        }
        return fields
    }

    static func parse(rawHeaders: String?, calendarPart: String? = nil) -> MailThreadHeaders {
        var value = MailThreadHeaders()
        if let rawHeaders, !rawHeaders.isEmpty {
            let fields = fields(rawHeaders)
            value.inReplyTo = fields.filter { $0.0 == "in-reply-to" }.flatMap { messageIDs($0.1) }
            let references = fields.filter { $0.0 == "references" }.flatMap { messageIDs($0.1) }
            value.references = Array(references.suffix(referenceLimit))
            if let index = fields.first(where: { $0.0 == "thread-index" })?.1 { value.conversationIndex = conversationRoot(index) }
        }
        if let calendarPart, let calendar = calendar(calendarPart) {
            value.calendarUID = calendar.uid; value.calendarMethod = calendar.method; value.calendarSequence = calendar.sequence
        }
        return value
    }

    /// Outlook's Thread-Index is base64: 6 header bytes then a 16-byte conversation GUID; replies append 5-byte blocks.
    static func conversationRoot(_ value: String) -> String? {
        let compact = value.filter { !$0.isWhitespace }
        guard let data = Data(base64Encoded: compact) ?? Data(base64Encoded: compact + "=") ?? Data(base64Encoded: compact + "=="), data.count >= 22 else { return nil }
        return data.prefix(22).map { String(format: "%02x", $0) }.joined()
    }

    /// A MIME part that begins at its own `Content-Type: text/calendar` header (as Mail's source gives it).
    static func calendar(_ part: String) -> (uid: String, method: String?, sequence: Int?)? {
        let text = String(part.prefix(calendarLimit)).replacingOccurrences(of: "\r\n", with: "\n")
        let body: String, encoding: String
        if let split = text.range(of: "\n\n") {
            let headers = fields(String(text[..<split.lowerBound]))
            encoding = headers.first { $0.0 == "content-transfer-encoding" }?.1.lowercased() ?? ""
            body = String(text[split.upperBound...])
        } else { encoding = ""; body = text }
        let decoded: String
        switch encoding {
        case "base64":
            let compact = body.split(separator: "\n").prefix { !$0.hasPrefix("--") }.joined().filter { !$0.isWhitespace }
            guard let data = Data(base64Encoded: compact), let string = String(data: data, encoding: .utf8) else { return nil }
            decoded = string
        case "quoted-printable": decoded = quotedPrintable(body)
        default: decoded = body
        }
        // Unfold iCalendar lines, then read UID/SEQUENCE from the first VEVENT and METHOD from VCALENDAR.
        var lines: [String] = []
        for line in decoded.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            if let first = line.first, first == " " || first == "\t", !lines.isEmpty { lines[lines.count - 1] += line.dropFirst() } else { lines.append(String(line)) }
        }
        func property(_ line: String) -> (String, String)? {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].split(separator: ";").first.map { $0.uppercased() } ?? ""
            return (name, String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
        }
        var method: String?, uid: String?, sequence: Int?, inEvent = false
        for line in lines {
            guard let (name, value) = property(line) else { continue }
            if name == "BEGIN", value.uppercased() == "VEVENT" { inEvent = true; continue }
            if name == "END", value.uppercased() == "VEVENT" { if uid != nil { break }; inEvent = false; continue }
            if name == "METHOD", !inEvent { method = value.uppercased() }
            if inEvent, name == "UID", uid == nil { uid = value }
            if inEvent, name == "SEQUENCE" { sequence = Int(value) }
        }
        guard let uid = uid?.trimmingCharacters(in: .whitespaces).lowercased(), !uid.isEmpty, uid.count <= 300 else { return nil }
        return (uid, method.flatMap { $0.isEmpty ? nil : String($0.prefix(20)) }, sequence)
    }

    static func quotedPrintable(_ text: String) -> String {
        var bytes: [UInt8] = []
        let source = Array(text.replacingOccurrences(of: "=\n", with: "").utf8)
        var index = 0
        while index < source.count {
            if source[index] == UInt8(ascii: "="), index + 2 < source.count, let value = UInt8(String(bytes: source[(index + 1)...(index + 2)], encoding: .ascii) ?? "", radix: 16) {
                bytes.append(value); index += 3
            } else { bytes.append(source[index]); index += 1 }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
