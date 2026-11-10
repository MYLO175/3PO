import SwiftUI

/// Source-free checks for the chat reply block reader. Fictional text only.
@main struct Checks {
    static func plain(_ text: AttributedString) -> String { String(text.characters) }

    @MainActor static func main() {
        let reply = """
        ## Your week
        Here is **the plan** for `Thursday`.
        Second line.

        - Studio at 10:00
        - Lunch with Alex
          - bring the *notes*
            - deeper still
        - [ ] parcel
        - [x] library book

        1. First
        1. Second
           continued here
        3. Third

        > A quoted line
        > - with a list

        ```swift
        let x = 1
          indented
        ```

        | Day | Hours | Note |
        |:----|------:|:----:|
        | Mon | 3 | a \\| b |
        | Tue | 5 |

        ---
        See [the guide](https://example.com).
        2026. was a busy year
        """
        let blocks = ChatMarkdown.parse(reply).blocks
        precondition(blocks.count == 9, "Expected nine blocks, got \(blocks.count): \(blocks)")

        guard case .heading(let heading) = blocks[0] else { preconditionFailure("Heading") }
        precondition(plain(heading) == "Your week")

        guard case .paragraph(let paragraph) = blocks[1] else { preconditionFailure("Paragraph") }
        precondition(plain(paragraph) == "Here is the plan for Thursday.\nSecond line.", "Inline syntax and line breaks stay as before")
        precondition(paragraph.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }, "Bold survives")
        precondition(paragraph.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true }, "Inline code survives")

        guard case .list(let bullets) = blocks[2] else { preconditionFailure("Bullets") }
        precondition(bullets.map(\.marker) == ["•", "•", "☐", "☑"])
        precondition(bullets[1].children.map { plain($0.text) } == ["bring the notes", "deeper still"], "One nesting level; deeper items are kept at that level")
        precondition(plain(bullets[2].text) == "parcel")

        guard case .list(let numbers) = blocks[3] else { preconditionFailure("Numbers") }
        precondition(numbers.map(\.marker) == ["1.", "2.", "3."], "Numbering counts from the first item")
        precondition(plain(numbers[1].text) == "Second\ncontinued here")

        guard case .quote(let quoted) = blocks[4], quoted.count == 2, case .list = quoted[1] else { preconditionFailure("Quote holds its own blocks") }

        guard case .code(let code) = blocks[5] else { preconditionFailure("Code") }
        precondition(code == "let x = 1\n  indented", "Code keeps its indentation and is not parsed as Markdown")

        guard case .table(let table) = blocks[6] else { preconditionFailure("Table") }
        precondition(table.header.map(plain) == ["Day", "Hours", "Note"])
        precondition(table.alignments == [.leading, .trailing, .center])
        precondition(table.rows.map { $0.map(plain) } == [["Mon", "3", "a | b"], ["Tue", "5", ""]], "Escaped pipes stay; short rows are padded")

        guard case .rule = blocks[7] else { preconditionFailure("Rule") }
        guard case .paragraph(let last) = blocks[8] else { preconditionFailure("Last paragraph") }
        precondition(plain(last) == "See the guide.\n2026. was a busy year", "Only a bullet or 1. interrupts a paragraph")
        precondition(last.runs.contains { $0.link == URL(string: "https://example.com") }, "Links stay links")

        // Plain prose reads exactly as the old inline-only rendering did.
        let prose = "Design studio at 10:00.\nLunch at 13:00.\n\nThe parcel needs collecting."
        let proseBlocks = ChatMarkdown.parse(prose).blocks
        precondition(proseBlocks.count == 2)
        if case .paragraph(let first) = proseBlocks[0] { precondition(plain(first) == "Design studio at 10:00.\nLunch at 13:00.") } else { preconditionFailure("Prose") }

        // A streaming reply with an unfinished fence or table still parses without losing text.
        let partial = ChatMarkdown.parse("Steps:\n```\nline one\nline tw")
        guard partial.blocks.count == 2, case .code(let open) = partial.blocks[1] else { preconditionFailure("Unfinished fence") }
        precondition(open == "line one\nline tw")
        let header = ChatMarkdown.parse("| A | B |")
        guard header.blocks.count == 1, case .paragraph = header.blocks[0] else { preconditionFailure("A lone header row is text until its delimiter arrives") }

        // Completed replies are cached; the cached and fresh readings agree.
        precondition(ChatMarkdown.document(reply, cached: true) == ChatMarkdown.parse(reply))
        precondition(ChatMarkdown.document(reply, cached: true) == ChatMarkdown.document(reply, cached: false))

        // Not lists, rules or headings.
        for text in ["#hashtag", "-dash", "**bold** start", "1.5 litres"] {
            guard case .paragraph = ChatMarkdown.parse(text).blocks.first else { preconditionFailure("\(text) is a paragraph") }
        }
        print("chat-markdown checks passed")
    }
}
