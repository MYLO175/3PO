import Foundation

/// How dictated words land in the message box. Settled phrases are added once and kept;
/// only the phrase still being heard can change, so a pause never removes earlier words.
/// The human may edit the box while listening; those edits are kept.
struct DictationDraft: Equatable {
    /// The box as it was when listening began, for Escape.
    let original: String
    /// The box without the words still being heard.
    private(set) var settled: String
    /// Words still being heard; the recogniser may revise them.
    private(set) var hearing = ""
    /// What dictation last put in the box, to notice the human's own edits.
    private(set) var shown: String
    /// The human typed after words still being heard; those words stay as shown and their
    /// settled version is skipped so nothing appears twice.
    private var skipUntilSettled = false

    init(draft: String) { original = draft; settled = draft; shown = draft }

    /// Brings in edits the human made since dictation last wrote to the box.
    mutating func adopt(_ draft: String) {
        guard draft != shown else { return }
        let tail = String(shown.dropFirst(settled.count))
        if !tail.isEmpty, draft.hasSuffix(tail) {
            settled = String(draft.dropLast(tail.count))
        } else {
            if !hearing.isEmpty { skipUntilSettled = true }
            settled = draft; hearing = ""
        }
        shown = draft
    }

    /// Applies one piece of recognised text and returns the new box text.
    mutating func receive(_ text: String, final: Bool) -> String {
        if skipUntilSettled {
            if final { skipUntilSettled = false }
            return shown
        }
        if final { settled = Self.join(settled, text); hearing = "" } else { hearing = text }
        shown = Self.join(settled, hearing)
        return shown
    }

    /// Joins dictated words onto existing text with one space, none before punctuation.
    static func join(_ text: String, _ words: String) -> String {
        var words = String(words.drop(while: { $0 == " " || $0 == "\t" }))
        guard let last = text.last else { return words }
        // A phrase that starts with the mark the last one ended on ("on?" then "? Hello") keeps one.
        if let first = words.first, first == last, ".,;:!?".contains(first) { words.removeFirst(); words = String(words.drop(while: { $0 == " " })) }
        guard !words.isEmpty else { return text }
        if last.isWhitespace || ".,;:!?)…".contains(words.first!) { return text + words }
        return text + " " + words
    }
}
