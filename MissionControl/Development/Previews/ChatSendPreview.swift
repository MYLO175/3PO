#if DEBUG
import SwiftUI
import AppKit

/// An offline stand-in for the AI. Like a real reply it starts with a few words, reads the preview's
/// own memory once, then streams a made-up answer too long for the widget, a few words at a time.
@MainActor final class ChatSendPreviewInference: PAInferenceConnection {
    var activeID = "fictional-chat-send", selectedModel = "fictional-model"
    var busy = false, usagePaused = false, inferenceVerified = true, hasSession = true
    /// The quick-ask lab answers briefly, like a quick request would be; the rest gets a long reply.
    /// `--quick-long` answers two short greetings, then gives a reply taller than the pill's message
    /// area, so it crosses the height where the area starts to scroll with earlier messages above it.
    static func reply(answer: Int) -> String {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--lab-quick-ask") else { return longReply }
        guard arguments.contains("--quick-long") else { return quickReply }
        return answer < 3 ? greetingReply : longReply
    }
    static let greetingReply = "Hello! How can I help? If you'd like to change something fictional, tell me what and I'll save it."
    static let quickReply = "Done. I moved the fictional design studio to Friday at 10:00 and kept lunch with Alex at 13:00.\n\nThis is a preview, so nothing in your calendar changed."
    static let longReply = Array(repeating: "Here is a fictional reply. Tomorrow starts with the design studio at 10:00 in Room 2.14, then lunch with Alex at 13:00. The parcel still needs collecting before 17:30.", count: 5).joined(separator: "\n\n")
    private var rounds = 0
    /// `--lab-chat-attention`: a request containing "what time" is answered with a question with
    /// answer buttons, and one containing "(fail)" fails before anything changes. Others answer normally.
    private func attentionCase(_ input: [[String: Any]]) -> String? {
        guard ProcessInfo.processInfo.arguments.contains("--lab-chat-attention"),
              let last = input.last(where: { $0["role"] as? String == "user" }),
              let data = try? JSONSerialization.data(withJSONObject: last), let text = String(data: data, encoding: .utf8)?.lowercased() else { return nil }
        if text.contains("(fail)") { return "fail" }
        if text.contains("what time") { return "question" }
        return nil
    }
    func streamResponse(input: [[String: String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String {
        throw ActionFailure.message("The chat-send preview only answers chat requests.")
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        rounds += 1
        switch attentionCase(input) {
        case "fail"?:
            // Long enough to close the pill (Escape) before it fails, as if the human had moved on.
            try await Task.sleep(for: .seconds(3))
            throw ActionFailure.message("Fictional failure: the calendar didn’t respond, so Trial event wasn’t added. Nothing changed.")
        case "question"?:
            try await Task.sleep(for: .milliseconds(400))
            let call = PAFunctionCall(id: "fictional-question-\(rounds)", name: "ask_clarification", namespace: "pa",
                                      arguments: "{\"question\":\"What time should the fictional lab meeting start?\",\"options\":[\"10:00\",\"14:00\",\"All day\"]}")
            return .init(text: "", output: [["type": "function_call", "call_id": call.id, "name": call.name, "arguments": call.arguments]], calls: [call])
        default: break
        }
        if rounds.isMultiple(of: 2) == false {
            for word in ["Let", " me", " check."] { try await Task.sleep(for: .milliseconds(150)); onDelta(word) }
            let call = PAFunctionCall(id: "fictional-read-memory-\(rounds)", name: "read_memory", namespace: "pa", arguments: "{\"query\":\"tomorrow\"}")
            return .init(text: "", output: [["type": "function_call", "call_id": call.id, "name": call.name, "arguments": call.arguments]], calls: [call])
        }
        let words = Self.reply(answer: rounds / 2).split(separator: " ", omittingEmptySubsequences: false)
        for start in stride(from: 0, to: words.count, by: 4) {
            try await Task.sleep(for: .milliseconds(40))
            onDelta((start == 0 ? "" : " ") + words[start..<min(start + 4, words.count)].joined(separator: " "))
        }
        return .init(text: Self.reply(answer: rounds / 2), output: [], calls: [])
    }
}

/// `--preview-chat-send`: the real dashboard with a long made-up chat and the offline stand-in AI, to
/// try sending messages. The chat's last message is nine hours old, and after each reply it is made
/// nine hours old again, so every send starts a new chat; `--recent` keeps everything in one chat.
/// Storage is disposable; sources, helpers and real AI never start. `--snapshot` sends several
/// messages by itself and writes window images, scroll positions and whether the chat showed any
/// text to /tmp, then quits.
struct ChatSendPreview: View {
    @Bindable var model: DashboardModel
    init(model: DashboardModel) {
        self.model = model
        // Set up before the first frame, so the default pages never mount.
        Self.prepare(model)
    }
    var body: some View {
        WorkspaceView(model: model).environment(\.calendarPreviewSnapshot, DesignFixtures.events)
            .onChange(of: model.assistant.busy) { _, busy in
                if !busy && !Self.keepsOneChat { model.assistant.ageChatSendPreview() }
            }
    }
    /// `--recent`, and the quick-ask lab (whose pill shows messages by time), keep everything in one chat.
    static var keepsOneChat: Bool { ProcessInfo.processInfo.arguments.contains("--recent") || ProcessInfo.processInfo.arguments.contains("--lab-quick-ask") }
    @MainActor private static var prepared = false
    @MainActor static func prepare(_ model: DashboardModel) {
        guard !prepared else { return }; prepared = true
        if ProcessInfo.processInfo.arguments.contains("--lab-chat-attention") {
            NotificationCoordinator.shared.labReminderDelay = 10
            // The installed 3PO already holds ⌥⇧Space, so the preview's pill starts on ⌃⌥Space
            // (its own preferences; change it in the preview's Settings → Chat).
            if UserDefaults.standard.string(forKey: QuickAskShortcut.key) == nil {
                UserDefaults.standard.set(QuickAskShortcut.controlOptionSpace.rawValue, forKey: QuickAskShortcut.key)
            }
        }
        let inference = ChatSendPreviewInference()
        model.inference.useChatGPTForFictionalEvaluation()
        model.chatGPT.activeID = inference.activeID
        model.chatGPT.inferenceVerified = true
        let suite = "3PO.preview.chat-send"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        let settings = UserDefaults(suiteName: suite) ?? .standard
        let images = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        model.assistant = AssistantService(connection: inference, container: model.container, settings: settings, imageDirectory: images)
        model.assistant.seedChatSendPreview(recent: keepsOneChat)
        DesignFixtures.seedReminders(model)
        let store = model.workspace, original = store.state.pages.map(\.id)
        store.addPage("Today", symbol: "sun.max")
        for kind in [WidgetKind.calendar, .reminders, .conversation] { store.addWidget(kind) }
        store.addPage("Planning", symbol: "calendar")
        store.addWidget(.calendar)
        for id in original { store.removePage(id) }
        if let today = store.state.pages.first?.id { store.select(today) }
    }
    /// `--snapshot`: the dashboard before sending, after typing, while the reply streams and after it
    /// completes. Each step writes the window's layers as they stand (`-layers.png`, what is on screen)
    /// and then a fresh redraw (`.png`), plus every scroll position to the log.
    @MainActor static func render(_ model: DashboardModel) async {
        prepare(model)
        let hosting = NSHostingView(rootView: ChatSendPreview(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 880), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = hosting
        window.appearance = NSAppearance(named: .darkAqua)
        window.makeKeyAndOrderFront(nil)
        var log: [String] = []
        func capture(_ step: String) {
            for (index, scroll) in scrollViews(hosting).enumerated() {
                let document = scroll.documentView?.frame.height ?? -1
                log.append("\(step) scroll \(index): content \(Int(document)) offset \(Int(scroll.contentView.bounds.minY)) visible \(Int(scroll.contentView.bounds.height)) at x \(Int(scroll.convert(scroll.bounds, to: nil).minX))")
            }
            if let layer = hosting.layer, let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(hosting.bounds.width), pixelsHigh: Int(hosting.bounds.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap) {
                context.cgContext.translateBy(x: 0, y: hosting.bounds.height); context.cgContext.scaleBy(x: 1, y: -1)
                layer.render(in: context.cgContext)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: EvaluationOutput.url("/tmp/missioncontrol-chat-send-\(step)-layers.png"), options: .atomic)
                // The chat transcript is the rightmost tall scroll view; a blank one has no light text.
                if let chat = scrollViews(hosting).filter({ $0.bounds.height > 100 }).max(by: { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }) {
                    let frame = chat.convert(chat.bounds, to: hosting)
                    var light = 0
                    for y in stride(from: Int(frame.minY), to: Int(frame.maxY), by: 2) {
                        for x in stride(from: Int(frame.minX), to: Int(frame.maxX), by: 2) where (bitmap.colorAt(x: x, y: y)?.brightnessComponent ?? 0) > 0.7 { light += 1 }
                    }
                    log.append("\(step) chat text pixels on screen: \(light)")
                }
            }
            hosting.layoutSubtreeIfNeeded(); hosting.displayIfNeeded()
            if let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: EvaluationOutput.url("/tmp/missioncontrol-chat-send-\(step).png"), options: .atomic)
            }
        }
        try? await Task.sleep(for: .seconds(2))
        capture("0-before")
        guard let composer = composers(hosting).first else { log.append("no message box"); return finish(log) }
        window.makeFirstResponder(composer)
        for send in 1...5 {
            // Type into the real message box a word at a time, then press Return, as a person would.
            for word in "Fictional question \(send): what is left for tomorrow, and is there anything I should move so that Thursday afternoon stays free for the essay?".split(separator: " ") {
                composer.insertText(word + " ", replacementRange: composer.selectedRange())
                try? await Task.sleep(for: .milliseconds(20))
            }
            try? await Task.sleep(for: .milliseconds(400))
            if send == 1 { capture("1-typed") } // The wrapped message box before sending.
            composer.insertNewline(nil)
            try? await Task.sleep(for: .milliseconds(350))
            capture("\(send)a-replying")
            for _ in 0..<100 where model.assistant.busy { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(600))
            capture("\(send)b-replied")
            log.append("send \(send): busy \(model.assistant.busy), error \(model.assistant.error ?? "none")")
        }
        finish(log)
    }
    @MainActor private static func finish(_ log: [String]) {
        try? log.joined(separator: "\n").write(to: EvaluationOutput.url("/tmp/missioncontrol-chat-send.log"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }
    private static func scrollViews(_ view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
    }
    private static func composers(_ view: NSView) -> [PAComposerTextView] {
        (view as? PAComposerTextView).map { [$0] } ?? view.subviews.flatMap(composers)
    }
}
#endif
