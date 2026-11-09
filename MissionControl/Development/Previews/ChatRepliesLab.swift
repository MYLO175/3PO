#if DEBUG
import SwiftUI
import AppKit

/// An offline stand-in for the AI that answers every chat message with the lab's formatted reply,
/// a few words at a time, so a streaming reply can be watched. Like the chat-send stand-in it reads
/// the preview's own memory once first. No real AI request is made.
@MainActor final class ChatRepliesLabInference: PAInferenceConnection {
    var activeID = "fictional-chat-send", selectedModel = "fictional-model"
    var busy = false, usagePaused = false, inferenceVerified = true, hasSession = true
    private var rounds = 0
    func streamResponse(input: [[String: String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String {
        throw ActionFailure.message("The replies lab only answers chat requests.")
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        rounds += 1
        if !rounds.isMultiple(of: 2) {
            let call = PAFunctionCall(id: "fictional-lab-read-\(rounds)", name: "read_memory", namespace: "pa", arguments: "{\"query\":\"week\"}")
            return .init(text: "", output: [["type": "function_call", "call_id": call.id, "name": call.name, "arguments": call.arguments]], calls: [call])
        }
        let words = ChatRepliesLab.reply.split(separator: " ", omittingEmptySubsequences: false)
        for start in stride(from: 0, to: words.count, by: 3) {
            try await Task.sleep(for: .milliseconds(35))
            onDelta((start == 0 ? "" : " ") + words[start..<min(start + 3, words.count)].joined(separator: " "))
        }
        return .init(text: ChatRepliesLab.reply, output: [], calls: [])
    }
}

/// `--preview-chat-send --lab-replies`: the real chat widget showing a made-up reply with a heading,
/// lists, a table, a quote, a code block and a link, beside a short list of what to check. Storage is
/// the chat-send preview's disposable in-memory store; sources, helpers and real AI never start.
/// Sending a message streams the same reply again. `--snapshot` writes
/// /tmp/missioncontrol-chat-replies-{light,dark}.png (the lab) and
/// /tmp/missioncontrol-chat-replies-reply-{light,dark}.png (the reply alone), then quits.
struct ChatRepliesLab: View {
    @Bindable var model: DashboardModel
    init(model: DashboardModel) {
        self.model = model
        // Set up before the first frame, so the default pages never mount.
        Self.seed(model)
    }
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ChatRepliesLabChecklist().frame(width: 260).padding(18)
            Divider()
            WorkspaceView(model: model).environment(\.calendarPreviewSnapshot, DesignFixtures.events)
        }
    }

    static let checks = [
        "Headings are a slightly heavier line, not a big title.",
        "Bullets, numbered steps and the nested items line up; checkbox items show a box.",
        "The table is a plain grid; the code block is monospaced on a faint background.",
        "You can drag to select and copy text within a paragraph or list item.",
        "Send any message: the same reply streams in smoothly, then settles.",
    ]

    static let reply = """
    ## This week at a glance
    Here’s a **fictional** plan built around the essay deadline on *Friday*.

    - Design studio on Monday at 10:00 in Room 2.14
    - Lunch with Alex on Tuesday at 13:00
      - Bring the printed studio notes
      - Ask about the shared `budget.xlsx` sheet
    - [ ] Collect the parcel before 17:30
    - [x] Return the library book

    ### Suggested order
    1. Draft the essay outline on Wednesday morning.
    2. Keep Thursday afternoon free for writing.
    3. Proofread on Friday before the 12:00 deadline.

    | Day | Free hours | Note |
    |:----|-----------:|:-----|
    | Wed | 3 | Morning only |
    | Thu | 5 | Best block for the essay |
    | Fri | 1 | Deadline at 12:00 |

    > Your tutor’s email said the word limit is firm, so leave time to trim.

    A short checklist you could paste into your notes:

    ```
    essay/
      outline.md      Wed
      draft.md        Thu
      final.pdf       Fri 12:00
    ```

    ---
    The [fictional course page](https://example.com/essay-guide) has the marking criteria.
    """

    /// Adds the lab's question and reply to the preview chat. Builds on the chat-send preview's setup
    /// (inference stand-in, disposable store, dashboard pages), so it can be combined with other chat labs.
    @MainActor private static var seeded = false
    @MainActor static func seed(_ model: DashboardModel) {
        guard !seeded else { return }; seeded = true
        ChatSendPreview.prepare(model)
        let suite = "3PO.preview.chat-send"
        let repository = ConversationRepository(container: model.container)
        if var conversations = try? repository.load(),
           let index = conversations.firstIndex(where: { $0.isPrimary == true && $0.accountID == model.assistant.connection.activeID }) {
            let now = Date.now
            conversations[index].turns += [
                .init(role: "user", content: "Fictional question: how should I plan the rest of this week around the essay?", completed: true, created: now.addingTimeInterval(-90)),
                .init(role: "assistant", content: reply, completed: true, created: now.addingTimeInterval(-80)),
            ]
            try? repository.save(conversations)
        }
        // A fresh service reads the seeded chat back from the disposable store.
        model.assistant = AssistantService(connection: ChatRepliesLabInference(), container: model.container, settings: UserDefaults(suiteName: suite) ?? .standard, imageDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        let store = model.workspace, original = store.state.pages.map(\.id)
        store.addPage("Replies", symbol: "sun.max")
        store.addWidget(.conversation, size: .extraLarge)
        if let widget = store.selected.widgets.first { var tall = widget; tall.rect = GridRect(x: 0, y: 0, w: 8, h: 8); store.update(tall) }
        for id in original { store.removePage(id) }
        if let page = store.state.pages.first?.id { store.select(page) }
    }

    /// `--snapshot`: draws the lab and the reply alone in light and dark, in a transparent window
    /// kept behind other windows, writes PNGs to /tmp and quits.
    @MainActor static func render(_ model: DashboardModel) async {
        seed(model)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let lab = NSHostingView(rootView: ChatRepliesLab(model: model))
            await write(lab, size: NSSize(width: 1400, height: 900), appearance: appearance, to: "/tmp/missioncontrol-chat-replies-\(name).png")
            let alone = NSHostingView(rootView: AssistantReplyText(content: reply, completed: true).padding(16).frame(width: 560, alignment: .leading).background(Color(nsColor: .windowBackgroundColor)))
            await write(alone, size: NSSize(width: 560, height: max(200, alone.fittingSize.height)), appearance: appearance, to: "/tmp/missioncontrol-chat-replies-reply-\(name).png")
        }
        NSApp.terminate(nil)
    }

    @MainActor private static func write(_ view: NSView, size: NSSize, appearance: NSAppearance.Name, to path: String) async {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.alphaValue = 0; window.ignoresMouseEvents = true
        window.appearance = NSAppearance(named: appearance); window.contentView = view
        window.orderBack(nil)
        try? await Task.sleep(for: .seconds(1.5))
        view.layoutSubtreeIfNeeded(); view.displayIfNeeded()
        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: EvaluationOutput.url(path), options: .atomic)
        }
        window.orderOut(nil)
    }
}

private struct ChatRepliesLabChecklist: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What to check").font(.headline)
            ForEach(ChatRepliesLab.checks, id: \.self) { check in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").foregroundStyle(.secondary)
                    Text(check).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Fictional data. Nothing here reads your sources or calls the AI.").font(.caption).foregroundStyle(.secondary).padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
