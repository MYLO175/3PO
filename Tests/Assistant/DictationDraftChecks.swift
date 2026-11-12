import Foundation

/// Source-free checks for how dictated words land in the message box. Fictional text only.
@main struct Checks {
    static var failures = 0
    static func expect(_ value: String, _ wanted: String, _ name: String) {
        if value != wanted { failures += 1; print("FAIL \(name): got \"\(value)\", wanted \"\(wanted)\"") }
    }

    static func main() {
        // A pause: the recogniser settles the first phrase and starts a new one. Earlier words stay.
        var state = DictationDraft(draft: "")
        expect(state.receive("Book the", final: false), "Book the", "volatile")
        expect(state.receive("Book the studio.", final: true), "Book the studio.", "settled")
        expect(state.receive("For", final: false), "Book the studio. For", "new phrase after pause")
        expect(state.receive("For Thursday.", final: true), "Book the studio. For Thursday.", "second settled")
        expect(state.receive("", final: false), "Book the studio. For Thursday.", "empty volatile")

        // Existing text: dictation goes after it with one space.
        state = DictationDraft(draft: "Hello")
        expect(state.receive("there", final: false), "Hello there", "after typed text")
        state = DictationDraft(draft: "Hello ")
        expect(state.receive(" there", final: true), "Hello there", "no double space")
        expect(DictationDraft.join("Hi", ", Alex"), "Hi, Alex", "no space before punctuation")
        expect(DictationDraft.join("Line\n", "next"), "Line\nnext", "after newline")
        expect(DictationDraft.join("What's going on?", "? Hello"), "What's going on? Hello", "no doubled question mark")
        expect(DictationDraft.join("Done.", "."), "Done.", "lone repeated full stop dropped")
        expect(DictationDraft.join("", " Hi"), "Hi", "empty box")

        // The human fixes an earlier word while a phrase is still being heard.
        state = DictationDraft(draft: "")
        _ = state.receive("Call Sam today.", final: true)
        _ = state.receive("About the", final: false)
        state.adopt("Call Sammy today. About the")
        expect(state.receive("About the parcel.", final: true), "Call Sammy today. About the parcel.", "edit earlier text kept")

        // The human types after words still being heard: nothing appears twice.
        state = DictationDraft(draft: "")
        _ = state.receive("Pick up", final: false)
        state.adopt("Pick up milk")
        expect(state.receive("Pick up the", final: false), "Pick up milk", "skip volatile after typing")
        expect(state.receive("Pick up the.", final: true), "Pick up milk", "skip that settled phrase")
        expect(state.receive("Thanks.", final: true), "Pick up milk Thanks.", "later phrases resume")

        // Escape puts the original back.
        state = DictationDraft(draft: "Draft")
        _ = state.receive("more words", final: true)
        expect(state.original, "Draft", "original kept")

        if failures > 0 { print("\(failures) dictation check(s) failed"); exit(1) }
        print("Dictation draft checks passed")
    }
}
