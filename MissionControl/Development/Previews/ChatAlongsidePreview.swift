#if DEBUG
import SwiftUI

/// An offline stand-in for the AI with the same two request lanes as the real providers.
/// A chat request streams a made-up reply; a background request stays in flight until cancelled.
@MainActor @Observable final class ChatAlongsidePreviewInference: PAInferenceConnection {
    let activeID = "fictional-chat-alongside"
    let selectedModel = "fictional-model"
    let usagePaused = false
    let inferenceVerified = true
    let hasSession = true
    private var lanes = PAInferenceLaneState()
    var busy: Bool { lanes.busy }
    var foregroundBusy: Bool { lanes.foreground }
    var backgroundBusy: Bool { lanes.background }
    static let reply = "Here is a fictional reply, written while the pretend brief is still being prepared. Tomorrow starts with the design studio at 10:00 in Room 2.14, then lunch with Alex at 13:00. The parcel still needs collecting before 17:30."

    private func answer(_ onDelta: (String) -> Void) async throws -> String {
        let lane = PAInferenceLane.current
        guard lanes.claim(lane) else { throw ActionFailure.message("Another fictional request is in progress.") }
        defer { lanes.release(lane) }
        guard lane == .foreground else { try await Task.sleep(for: .seconds(3600)); return "{}" }
        let words = Self.reply.split(separator: " ")
        for (index, word) in words.enumerated() {
            try await Task.sleep(for: .milliseconds(90))
            onDelta((index == 0 ? "" : " ") + word)
        }
        return Self.reply
    }
    func streamResponse(input: [[String: String]], instructions: String, model: String?, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> String {
        try await answer(onDelta)
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        .init(text: try await answer(onDelta), output: [], calls: [])
    }
    func toolResponse(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose, onDelta: @escaping (String) -> Void) async throws -> PAResponse {
        .init(text: try await answer(onDelta), output: [], calls: [])
    }
    func typedResult(input: [[String: Any]], instructions: String, tools: [[String: Any]], model: String, effort: String, purpose: AIRequestPurpose) async throws -> PAResponse {
        .init(text: try await answer { _ in }, output: [], calls: [])
    }
}

/// `--preview-chat-approval --lab-alongside`: the real chat with a pretend "Preparing today's brief…"
/// request held in flight, to try sending while background work runs. Storage is in memory; sources,
/// helpers and real AI never start.
struct ChatAlongsidePreview: View {
    @Bindable var model: DashboardModel
    init(model: DashboardModel) { self.model = model; Self.seed(model) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("What to check").font(.headline)
                Text("• The line above the message box says the brief is being prepared in the background.")
                Text("• Type a message and press Send: it sends at once and a made-up reply streams in.")
                Text("• While the reply streams, the brief line stays; Stop ends only the reply.")
                Text("• Send again straight after: no waiting for the brief.")
                Text("• \"Finish the pretend brief\" removes the line; the chat is otherwise unchanged.")
                Button(model.briefings.busy ? "Finish the pretend brief" : "Start the pretend brief") {
                    if model.briefings.busy { Self.finishBackground(model) } else { Self.startBackground(model) }
                }.padding(.top, 4)
            }.font(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            AssistantPanel(model: model, assistant: model.assistant, readingMode: .constant(false))
        }.padding(20).frame(minWidth: 650, minHeight: 700).preferredColorScheme(.dark)
    }

    @MainActor private static var seeded = false
    @MainActor private static var background: Task<Void, Never>?
    /// Fictional provider, empty in-memory chat and the held background request.
    @MainActor static func seed(_ model: DashboardModel) {
        guard !seeded, ProcessInfo.processInfo.arguments.contains("--preview-chat-approval") else { return }; seeded = true
        model.inference.useFictionalProvider(ChatAlongsidePreviewInference())
        let suite = "3PO.preview.chat-alongside"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        let settings = UserDefaults(suiteName: suite) ?? .standard
        let images = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        model.assistant = AssistantService(connection: model.inference.foreground, container: model.container, settings: settings, imageDirectory: images)
        startBackground(model)
    }
    @MainActor static func startBackground(_ model: DashboardModel) {
        guard background == nil else { return }
        model.briefings.busy = true
        background = Task {
            _ = try? await model.inference.typedResult(input: [], instructions: "", tools: [], model: model.inference.selectedModel, effort: "medium", purpose: .brief)
            model.briefings.busy = false; background = nil
        }
    }
    @MainActor static func finishBackground(_ model: DashboardModel) { background?.cancel() }
}
#endif
