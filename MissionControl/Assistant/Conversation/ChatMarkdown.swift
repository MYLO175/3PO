import SwiftUI

/// Block-level Markdown for chat replies: paragraphs, modest headings, lists with one level of
/// nesting, quotes, code blocks, simple tables and rules. Inline syntax (bold, italic, inline code,
/// links) still uses Foundation's inline-only parser, exactly as replies did before. Nothing is
/// fetched or executed: images are not loaded and HTML stays text.
struct ChatMarkdownDocument: Equatable {
    var blocks: [ChatMarkdownBlock]
}

indirect enum ChatMarkdownBlock: Equatable {
    case paragraph(AttributedString)
    case heading(AttributedString)
    case list([ChatMarkdownListItem])
    case quote([ChatMarkdownBlock])
    case code(String)
    case table(ChatMarkdownTable)
    case rule
}

struct ChatMarkdownListItem: Equatable {
    var marker: String
    var text: AttributedString
    var children: [ChatMarkdownListItem] = []
}

struct ChatMarkdownTable: Equatable {
    enum Alignment: Equatable { case leading, center, trailing }
    var header: [AttributedString]
    var rows: [[AttributedString]]
    var alignments: [Alignment]
}

enum ChatMarkdown {
    private final class Box { let document: ChatMarkdownDocument; init(_ document: ChatMarkdownDocument) { self.document = document } }
    @MainActor private static let cache: NSCache<NSString, Box> = { let cache = NSCache<NSString, Box>(); cache.countLimit = 300; return cache }()

    /// Completed replies are parsed once and reused when a row is drawn again; a streaming reply is
    /// parsed fresh for each update and never fills the cache with partial text.
    @MainActor static func document(_ text: String, cached: Bool) -> ChatMarkdownDocument {
        guard cached else { return parse(text) }
        if let hit = cache.object(forKey: text as NSString) { return hit.document }
        let value = parse(text)
        cache.setObject(Box(value), forKey: text as NSString)
        return value
    }

    static func parse(_ text: String) -> ChatMarkdownDocument {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        return .init(blocks: blocks(lines[...]))
    }

    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    // MARK: Blocks

    private static func blocks(_ lines: ArraySlice<String>) -> [ChatMarkdownBlock] {
        var result: [ChatMarkdownBlock] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { result.append(.paragraph(inline(paragraph.joined(separator: "\n")))); paragraph = [] }
        }
        var i = lines.startIndex
        while i < lines.endIndex {
            let line = lines[i], trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { flush(); i += 1; continue }
            if let fence = fence(trimmed) {
                flush()
                let indent = leadingSpaces(line)
                var body: [String] = []
                i += 1
                while i < lines.endIndex, !closes(lines[i], fence) { body.append(dropSpaces(lines[i], upTo: indent)); i += 1 }
                if i < lines.endIndex { i += 1 }
                result.append(.code(body.joined(separator: "\n")))
                continue
            }
            if let text = heading(trimmed) { flush(); result.append(.heading(inline(text))); i += 1; continue }
            if isRule(trimmed) { flush(); result.append(.rule); i += 1; continue }
            if trimmed.hasPrefix(">") {
                flush()
                var inner: [String] = []
                while i < lines.endIndex {
                    let quoted = lines[i].trimmingCharacters(in: .whitespaces)
                    guard quoted.hasPrefix(">") else { break }
                    var rest = quoted.dropFirst()
                    if rest.first == " " { rest = rest.dropFirst() }
                    inner.append(String(rest)); i += 1
                }
                result.append(.quote(blocks(inner[...])))
                continue
            }
            if let table = table(lines, at: i) { flush(); result.append(.table(table.value)); i = table.next; continue }
            // As in CommonMark, only a bullet or "1." can interrupt a paragraph ("2026. was…" cannot).
            if let marker = listMarker(line), paragraph.isEmpty || (marker.indent < 4 && (!marker.ordered || marker.number == 1)) {
                flush()
                let list = list(lines, from: i, base: marker)
                result.append(.list(list.items)); i = list.next
                continue
            }
            paragraph.append(trimmed)
            i += 1
        }
        flush()
        return result
    }

    private static func startsBlock(_ trimmed: String) -> Bool {
        fence(trimmed) != nil || heading(trimmed) != nil || isRule(trimmed) || trimmed.hasPrefix(">")
    }

    private static func leadingSpaces(_ line: String) -> Int {
        var count = 0
        for character in line {
            if character == " " { count += 1 } else if character == "\t" { count += 4 } else { break }
        }
        return count
    }

    private static func dropSpaces(_ line: String, upTo count: Int) -> String {
        var dropped = 0, index = line.startIndex
        while index < line.endIndex, dropped < count, line[index] == " " { dropped += 1; index = line.index(after: index) }
        return String(line[index...])
    }

    // MARK: Code, headings, rules

    private static func fence(_ trimmed: String) -> String? {
        for mark in ["```", "~~~"] where trimmed.hasPrefix(mark) {
            let run = trimmed.prefix(while: { $0 == mark.first })
            // A backtick fence's info string cannot contain backticks (that would be inline code).
            if mark == "```", trimmed.dropFirst(run.count).contains("`") { return nil }
            return String(run)
        }
        return nil
    }

    private static func closes(_ line: String, _ fence: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let first = fence.first, trimmed.hasPrefix(fence) else { return false }
        return trimmed.allSatisfy { $0 == first }
    }

    private static func heading(_ trimmed: String) -> String? {
        let hashes = trimmed.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // Optional closing hashes: "## Plan ##".
        if let closing = text.range(of: " #+$", options: .regularExpression) { text = String(text[..<closing.lowerBound]) }
        return text.isEmpty ? nil : text
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    // MARK: Lists

    private struct Marker {
        var indent: Int
        var ordered: Bool
        var number: Int
        var text: String
    }

    private static func listMarker(_ line: String) -> Marker? {
        let indent = leadingSpaces(line)
        guard indent < 12 else { return nil }
        let rest = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let first = rest.first else { return nil }
        if "-*+".contains(first) {
            let after = rest.dropFirst()
            guard after.first == " " || after.first == "\t" else { return nil }
            return Marker(indent: indent, ordered: false, number: 0, text: after.trimmingCharacters(in: .whitespaces))
        }
        let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
        guard (1...9).contains(digits.count) else { return nil }
        let tail = rest.dropFirst(digits.count)
        guard let delimiter = tail.first, delimiter == "." || delimiter == ")" else { return nil }
        let after = tail.dropFirst()
        guard after.first == " " || after.first == "\t" else { return nil }
        return Marker(indent: indent, ordered: true, number: Int(digits) ?? 1, text: after.trimmingCharacters(in: .whitespaces))
    }

    /// A checkbox item ("- [ ] task") shows a box instead of the bullet.
    private static func item(_ marker: Marker, label: String, lines: [String]) -> ChatMarkdownListItem {
        var text = lines.joined(separator: "\n"), shown = label
        if !marker.ordered {
            if text.hasPrefix("[ ] ") { shown = "☐"; text.removeFirst(4) }
            else if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") { shown = "☑"; text.removeFirst(4) }
        }
        return .init(marker: shown, text: inline(text))
    }

    /// One level of nesting: anything indented under an item becomes its child; deeper levels are
    /// shown at that same child level rather than dropped.
    private static func list(_ lines: ArraySlice<String>, from start: Int, base: Marker) -> (items: [ChatMarkdownListItem], next: Int) {
        struct Open { var marker: Marker; var lines: [String] }
        var items: [ChatMarkdownListItem] = []
        var top: Open? = nil, children: [ChatMarkdownListItem] = [], child: Open? = nil
        var topIndex = 0, childIndex = 0, childStart: Int? = nil
        func closeChild() {
            guard let open = child else { return }
            let label = open.marker.ordered ? "\((childStart ?? 1) + childIndex)." : "◦"
            children.append(item(open.marker, label: label, lines: open.lines)); childIndex += 1; child = nil
        }
        func closeTop() {
            closeChild()
            guard let open = top else { return }
            let label = open.marker.ordered ? "\(base.number + topIndex)." : "•"
            var value = item(open.marker, label: label, lines: open.lines); value.children = children
            items.append(value); topIndex += 1; top = nil; children = []; childIndex = 0; childStart = nil
        }
        var i = start, afterBlank = false
        while i < lines.endIndex {
            let line = lines[i], trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                // A blank line continues the list only if more of it follows.
                var j = i + 1
                while j < lines.endIndex, lines[j].trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }
                guard j < lines.endIndex else { break }
                if let next = listMarker(lines[j]), next.indent >= base.indent + 2 || next.ordered == base.ordered { i = j; afterBlank = true; continue }
                if leadingSpaces(lines[j]) >= base.indent + 2, !startsBlock(lines[j].trimmingCharacters(in: .whitespaces)) { i = j; afterBlank = true; continue }
                break
            }
            if let marker = listMarker(line), !isRule(trimmed) {
                if marker.indent < base.indent + 2 {
                    guard marker.ordered == base.ordered else { break }
                    closeTop(); top = Open(marker: marker, lines: [marker.text])
                } else {
                    closeChild()
                    if childStart == nil { childStart = marker.ordered ? marker.number : 1 }
                    if top == nil { top = Open(marker: base, lines: [""]) }
                    child = Open(marker: marker, lines: [marker.text])
                }
                afterBlank = false; i += 1; continue
            }
            if startsBlock(trimmed) || (table(lines, at: i) != nil) { break }
            let indented = leadingSpaces(line) >= base.indent + 2
            guard indented || !afterBlank else { break }
            // A continuation line joins the nearest open item.
            if child != nil, leadingSpaces(line) >= (child?.marker.indent ?? 0) + 2 { child?.lines.append(trimmed) }
            else if child != nil, !afterBlank { child?.lines.append(trimmed) }
            else { closeChild(); top?.lines.append(trimmed) }
            afterBlank = false; i += 1
        }
        closeTop()
        return (items, i)
    }

    // MARK: Tables

    private static func table(_ lines: ArraySlice<String>, at i: Int) -> (value: ChatMarkdownTable, next: Int)? {
        guard lines[i].contains("|"), i + 1 < lines.endIndex, let alignments = delimiterRow(lines[i + 1]) else { return nil }
        let header = cells(lines[i])
        guard header.count == alignments.count else { return nil }
        var rows: [[AttributedString]] = [], j = i + 2
        while j < lines.endIndex {
            let line = lines[j], trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, line.contains("|"), !startsBlock(trimmed) else { break }
            var row = cells(line)
            if row.count > header.count { row = Array(row.prefix(header.count)) }
            while row.count < header.count { row.append("") }
            rows.append(row.map(inline)); j += 1
        }
        return (.init(header: header.map(inline), rows: rows, alignments: alignments), j)
    }

    private static func delimiterRow(_ line: String) -> [ChatMarkdownTable.Alignment]? {
        guard line.contains("-") else { return nil }
        let parts = cells(line)
        guard !parts.isEmpty else { return nil }
        var result: [ChatMarkdownTable.Alignment] = []
        for part in parts {
            let left = part.hasPrefix(":"), right = part.hasSuffix(":")
            let dashes = part.dropFirst(left ? 1 : 0).dropLast(right && part.count > 1 ? 1 : 0)
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            result.append(left && right ? .center : right ? .trailing : .leading)
        }
        // A single column needs pipes, or "---" would be a rule.
        if result.count == 1 && !line.contains("|") { return nil }
        return result
    }

    /// Splits on pipes outside inline code; "\|" is a literal pipe.
    private static func cells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") && !text.hasSuffix("\\|") { text.removeLast() }
        var result: [String] = [], current = "", inCode = false, escaped = false
        for character in text {
            if escaped { if character != "|" { current.append("\\") }; current.append(character); escaped = false; continue }
            if character == "\\" { escaped = true; continue }
            if character == "`" { inCode.toggle() }
            if character == "|" && !inCode { result.append(current.trimmingCharacters(in: .whitespaces)); current = ""; continue }
            current.append(character)
        }
        if escaped { current.append("\\") }
        result.append(current.trimmingCharacters(in: .whitespaces))
        return result
    }
}

/// Draws a parsed reply. Each block is its own selectable text; fonts and colours follow the
/// surrounding view, so a heading is a slightly heavier line rather than a title.
struct ChatMarkdownView: View {
    var document: ChatMarkdownDocument
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(document.blocks.indices, id: \.self) { index in
                ChatMarkdownBlockView(block: document.blocks[index])
            }
        }
    }
}

private struct ChatMarkdownBlockView: View {
    var block: ChatMarkdownBlock
    var body: some View {
        switch block {
        case .paragraph(let text):
            Text(text)
        case .heading(let text):
            Text(text).fontWeight(.semibold).padding(.top, 2)
        case .list(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items.indices, id: \.self) { index in
                    row(items[index])
                    if !items[index].children.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(items[index].children.indices, id: \.self) { child in row(items[index].children[child]) }
                        }.padding(.leading, 20)
                    }
                }
            }
        case .quote(let blocks):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(blocks.indices, id: \.self) { index in AnyView(ChatMarkdownBlockView(block: blocks[index])) }
            }
            .foregroundStyle(.secondary)
            .padding(.leading, 11)
            .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1.5).fill(.tertiary).frame(width: 3) }
        case .code(let code):
            ScrollView(.horizontal) {
                Text(code).font(.system(.callout, design: .monospaced)).lineSpacing(2).padding(.horizontal, 10).padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
        case .table(let table):
            ViewThatFits(in: .horizontal) {
                grid(table)
                ScrollView(.horizontal) { grid(table) }.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        case .rule:
            Divider().padding(.vertical, 2)
        }
    }

    private func row(_ item: ChatMarkdownListItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(item.marker).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 14, alignment: .trailing)
            Text(item.text)
        }
    }

    private func grid(_ table: ChatMarkdownTable) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
            GridRow {
                ForEach(table.header.indices, id: \.self) { column in
                    Text(table.header[column]).fontWeight(.semibold).gridColumnAlignment(alignment(table.alignments[column]))
                }
            }
            Divider()
            ForEach(table.rows.indices, id: \.self) { row in
                if row > 0 { Divider().opacity(0.5) }
                GridRow {
                    ForEach(table.rows[row].indices, id: \.self) { column in Text(table.rows[row][column]) }
                }
            }
        }
        .fixedSize()
        .padding(.vertical, 2)
    }

    private func alignment(_ value: ChatMarkdownTable.Alignment) -> HorizontalAlignment {
        switch value { case .leading: .leading; case .center: .center; case .trailing: .trailing }
    }
}
