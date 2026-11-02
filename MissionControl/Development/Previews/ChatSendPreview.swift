#if DEBUG
import SwiftUI
import AppKit

/// An offline stand-in for the AI. Like a real reply it starts with a few words, reads the preview's
/// own memory once, then streams a short made-up answer word by word.
@MainActor final class ChatSendPreviewInference: PAInferenceConnection {
    var activeID = "fictional-chat-send", selectedModel = "fictional-model"
    var busy = false, usagePaused = false, inferenceVerified = true, hasSession = true
    static let reply = "Here is a fictional reply. Tomorrow starts with the design studio at 10:00, then lunch with Alex. Nothing else needs doing tonight."
    private var rounds = 0
    func streamResponse(input: [[String: String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String {
        throw ActionFailure.message("The chat-send preview only answers chat requests.")
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        rounds += 1
        if rounds.isMultiple(of: 2) == false {
            for word in ["Let", " me", " check."] { try await Task.sleep(for: .milliseconds(150)); onDelta(word) }
            let call = PAFunctionCall(id: "fictional-read-memory-\(rounds)", name: "read_memory", namespace: "pa", arguments: "{\"query\":\"tomorrow\"}")
            return .init(text: "", output: [["type": "function_call", "call_id": call.id, "name": call.name, "arguments": call.arguments]], calls: [call])
        }
        for (index, word) in Self.reply.split(separator: " ").enumerated() {
            try await Task.sleep(for: .milliseconds(60))
            onDelta((index == 0 ? "" : " ") + word)
        }
        return .init(text: Self.reply, output: [], calls: [])
    }
}

/// `--preview-chat-send`: the real dashboard with a long made-up chat and the offline stand-in AI, to
/// try sending a message. By default the chat's last message is nine hours old, so sending starts a
/// new chat; `--recent` keeps it in the same chat. Storage is disposable; sources, helpers and real AI
/// never start. `--snapshot` sends one message by itself and writes window images and scroll
/// positions to /tmp, then quits.
struct ChatSendPreview: View {
    @Bindable var model: DashboardModel
    init(model: DashboardModel) {
        self.model = model
        // Set up before the first frame, so the default pages never mount.
        Self.prepare(model)
    }
    var body: some View {
        WorkspaceView(model: model).environment(\.calendarPreviewSnapshot, DesignFixtures.events)
    }
    @MainActor private static var prepared = false
    @MainActor static func prepare(_ model: DashboardModel) {
        guard !prepared else { return }; prepared = true
        let inference = ChatSendPreviewInference()
        model.inference.useChatGPTForFictionalEvaluation()
        model.chatGPT.activeID = inference.activeID
        model.chatGPT.inferenceVerified = true
        let suite = "3PO.preview.chat-send"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        let settings = UserDefaults(suiteName: suite) ?? .standard
        let images = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        model.assistant = AssistantService(connection: inference, container: model.container, settings: settings, imageDirectory: images)
        model.assistant.seedChatSendPreview(recent: ProcessInfo.processInfo.arguments.contains("--recent"))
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
            }
            hosting.layoutSubtreeIfNeeded(); hosting.displayIfNeeded()
            if let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: EvaluationOutput.url("/tmp/missioncontrol-chat-send-\(step).png"), options: .atomic)
            }
        }
        try? await Task.sleep(for: .seconds(2))
        capture("1-before")
        // Type into the real message box a word at a time, then press Return, as a person would.
        guard let composer = composers(hosting).first else { log.append("no message box"); return finish(log) }
        window.makeFirstResponder(composer)
        for word in "Fictional question: what is left for tomorrow, and is there anything I should move so that Thursday afternoon stays free for the essay?".split(separator: " ") {
            composer.insertText(word + " ", replacementRange: composer.selectedRange())
            try? await Task.sleep(for: .milliseconds(30))
        }
        try? await Task.sleep(for: .milliseconds(300))
        capture("2-typed")
        composer.insertNewline(nil)
        log.append("sent: busy \(model.assistant.busy), error \(model.assistant.error ?? "none")")
        try? await Task.sleep(for: .milliseconds(400))
        capture("3-replying")
        try? await Task.sleep(for: .seconds(5))
        capture("4-replied")
        log.append("done: busy \(model.assistant.busy), error \(model.assistant.error ?? "none")")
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
