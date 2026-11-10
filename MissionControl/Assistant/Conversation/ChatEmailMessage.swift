import Foundation

/// Reads the subject, sender, date and plain-text body of a dropped email (.eml, RFC 5322 / MIME).
/// Local and source-free: it never opens Mail and never follows links or attachments.
struct ChatEmailMessage: Equatable {
    var subject: String
    var from: String
    var date: String
    var body: String

    /// Text kept as the document: a short header, then the body.
    var documentText: String {
        var lines: [String] = []
        if !subject.isEmpty { lines.append("Subject: " + subject) }
        if !from.isEmpty { lines.append("From: " + from) }
        if !date.isEmpty { lines.append("Date: " + date) }
        return (lines + ["", body]).joined(separator: "\n")
    }
    var title: String { subject.isEmpty ? "Email" : subject }

    enum Failure: Error { case format }

    static func parse(_ data: Data) throws -> ChatEmailMessage {
        guard let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { throw Failure.format }
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let (headers, body) = split(text)
        guard !headers.isEmpty, headers["from"] != nil || headers["subject"] != nil || headers["date"] != nil else { throw Failure.format }
        let content = plainBody(headers: headers, body: body)
        return ChatEmailMessage(subject: decodeWords(headers["subject"] ?? ""), from: decodeWords(headers["from"] ?? ""),
                                date: headers["date"] ?? "", body: content.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Unfolds header lines and returns lower-cased names (first occurrence wins) and the body.
    static func split(_ text: String) -> ([String: String], String) {
        let parts = text.components(separatedBy: "\n\n")
        let head = parts.first ?? "", body = parts.dropFirst().joined(separator: "\n\n")
        var headers: [String: String] = [:], last: String?
        for line in head.components(separatedBy: "\n") {
            if let first = line.first, first == " " || first == "\t", let name = last {
                headers[name, default: ""] += " " + line.trimmingCharacters(in: .whitespaces)
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { last = nil; continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty, !name.contains(" ") else { last = nil; continue }
            if headers[name] == nil { headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces); last = name } else { last = nil }
        }
        return (headers, body)
    }
    static func parameter(_ name: String, in value: String) -> String? {
        for piece in value.components(separatedBy: ";").dropFirst() {
            let pair = piece.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, pair[0].lowercased() == name { return pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        }
        return nil
    }
    /// The first text/plain part, else the first text/html part with tags removed.
    static func plainBody(headers: [String: String], body: String, depth: Int = 0) -> String {
        let type = headers["content-type"] ?? "text/plain"
        let media = type.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() ?? "text/plain"
        if media.hasPrefix("multipart/"), depth < 5, let boundary = parameter("boundary", in: type) {
            let parts = body.components(separatedBy: "--" + boundary).dropFirst()
                .filter { !$0.hasPrefix("--") }.map { split($0.hasPrefix("\n") ? String($0.dropFirst()) : $0) }
            let preferred = parts.first { ($0.0["content-type"] ?? "text/plain").lowercased().hasPrefix("text/plain") && !attachment($0.0) }
                ?? parts.first { ($0.0["content-type"] ?? "").lowercased().hasPrefix("multipart/") }
                ?? parts.first { ($0.0["content-type"] ?? "").lowercased().hasPrefix("text/html") && !attachment($0.0) }
            guard let preferred else { return "" }
            return plainBody(headers: preferred.0, body: preferred.1, depth: depth + 1)
        }
        guard media.hasPrefix("text/") || headers["content-type"] == nil else { return "" }
        let decoded = decode(body, encoding: headers["content-transfer-encoding"] ?? "", charset: parameter("charset", in: type) ?? "utf-8")
        return media == "text/html" ? stripHTML(decoded) : decoded
    }
    static func attachment(_ headers: [String: String]) -> Bool { (headers["content-disposition"] ?? "").lowercased().hasPrefix("attachment") }
    static func string(_ data: Data, charset: String) -> String {
        let name = charset.lowercased()
        let encoding: String.Encoding = name.contains("8859-1") || name == "latin1" ? .isoLatin1 : name.contains("1252") ? .windowsCP1252 : name.contains("ascii") ? .ascii : .utf8
        return String(data: data, encoding: encoding) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }
    static func decode(_ body: String, encoding: String, charset: String) -> String {
        switch encoding.lowercased().trimmingCharacters(in: .whitespaces) {
        case "base64":
            let compact = body.components(separatedBy: .whitespacesAndNewlines).joined()
            return Data(base64Encoded: compact).map { string($0, charset: charset) } ?? ""
        case "quoted-printable":
            return string(quotedPrintable(body.replacingOccurrences(of: "=\n", with: ""), underscoreSpace: false), charset: charset)
        default:
            return body
        }
    }
    static func quotedPrintable(_ text: String, underscoreSpace: Bool) -> Data {
        var bytes: [UInt8] = [], scalars = Array(text.utf8), index = 0
        while index < scalars.count {
            let byte = scalars[index]
            if byte == UInt8(ascii: "="), index + 2 < scalars.count, let value = UInt8(String(decoding: scalars[(index + 1)...(index + 2)], as: UTF8.self), radix: 16) {
                bytes.append(value); index += 3; continue
            }
            bytes.append(underscoreSpace && byte == UInt8(ascii: "_") ? UInt8(ascii: " ") : byte); index += 1
        }
        return Data(bytes)
    }
    /// RFC 2047 encoded words, e.g. =?UTF-8?B?...?= or =?ISO-8859-1?Q?...?=.
    static func decodeWords(_ value: String) -> String {
        guard let pattern = try? NSRegularExpression(pattern: "=\\?([^?]+)\\?([bBqQ])\\?([^?]*)\\?=(\\s+(?==\\?))?") else { return value }
        let source = value as NSString
        var result = "", cursor = 0
        for match in pattern.matches(in: value, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let charset = source.substring(with: match.range(at: 1)), mode = source.substring(with: match.range(at: 2)).lowercased(), payload = source.substring(with: match.range(at: 3))
            let data = mode == "b" ? Data(base64Encoded: payload) : quotedPrintable(payload, underscoreSpace: true)
            result += data.map { string($0, charset: charset) } ?? source.substring(with: match.range)
            cursor = NSMaxRange(match.range)
        }
        result += source.substring(from: cursor)
        return result.trimmingCharacters(in: .whitespaces)
    }
    static func stripHTML(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<br\\s*/?>|</p>|</div>|</li>|</tr>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, value) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'"] { text = text.replacingOccurrences(of: entity, with: value) }
        return text
    }
}
