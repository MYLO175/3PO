#if DEBUG
import SwiftUI
import AppKit

/// `--preview-settings --lab-models` (add `--lab-claude-api` to open on the Claude API route): the real "Model and reasoning for each kind of work"
/// section with a fictional ChatGPT model list, a preview-only provider switch and what a job
/// starting now would capture. Choices are saved in the preview copy's own preferences;
/// sources, helpers and AI never start, and the human's provider is never changed.
struct ChoreModelsPreview: View {
    @Bindable var model: DashboardModel
    /// `--lab-claude-api` opens on the Claude API route (12 November).
    @State private var provider: PAProvider = ProcessInfo.processInfo.arguments.contains("--lab-claude-api") ? .claudeAPI : .chatGPT
    /// A preview-only connection: its key lives in memory and is gone when this copy quits.
    @State private var api = ClaudeAPIConnection(store: .memory())

    static let fictionalChatGPT = [PAModelOption(id: "gpt-fictional-large", name: "Fictional Large"),
                                   PAModelOption(id: "gpt-fictional-quick", name: "Fictional Quick")]
    private var catalogue: [PAModelOption] {
        provider == .chatGPT ? Self.fictionalChatGPT : (provider == .claudeAPI ? ClaudeAPIConnection.models : ClaudeCodeConnection.models).map { .init(id: $0.id, name: $0.name) }
    }
    private var mainModel: String { catalogue[0].id }
    private let checks = [
        "Chat starts at Low and Background at High. Email checking shows its saved model and level (this is its only picker since the 16 November Settings tidy).",
        "Pick a model and a level for Chat. The table below changes for chat, Review conversations and setup only; safety checks stay Medium on the main model.",
        "Switch the provider to Claude. Chat and Background go back to “Same as main model”; switch back and your ChatGPT picks return.",
        "The caption under the section says higher reasoning is slower and uses more of the plan's allowance.",
        "Switch the provider to Claude API. The section below it is the real one from Settings: paste a key, then Check access sends one source-free request to Anthropic with that key. In this preview the key is kept in memory only and is forgotten when you quit; nothing reaches your Keychain or the installed 3PO."
    ]

    var body: some View {
        Form {
            Section("What to check") {
                ForEach(Array(checks.enumerated()), id: \.offset) { _, text in
                    Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "circle.fill").font(.system(size: 5)) }
                }
            }
            Section("Provider (preview only)") {
                Picker("Use", selection: $provider) { ForEach(PAProvider.allCases, id: \.self) { Text($0.displayName).tag($0) } }.pickerStyle(.segmented)
                Text("Main model: \(catalogue[0].name) (fictional choice)").font(.caption).foregroundStyle(.secondary)
            }
            if provider == .claudeAPI { ClaudeAPIConnectionView(connection: api) }
            ChoreModelSettings(chores: model.inference.chores, provider: provider, catalogue: catalogue, mainModel: mainModel, email: model.emailSummaries)
            Section("A job starting now would use") {
                ForEach(AIRequestPurpose.allCases) { purpose in
                    let choice = model.inference.chores.choice(for: purpose, mainModel: mainModel, catalogue: catalogue.map(\.id))
                    LabeledContent(purpose.title) {
                        Text((catalogue.first { $0.id == choice.model }?.name ?? choice.model) + " · " + (PAReasoningEffort(rawValue: choice.effort)?.title ?? choice.effort))
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Email checking reads its own saved model and level, set in the Email checking row above.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 700, minHeight: 640)
    }

    /// `--snapshot`: draws the preview in light and dark into PNGs offscreen, then quits.
    @MainActor static func render(_ model: DashboardModel) async {
        for (name, appearance, scheme) in [("light", NSAppearance.Name.aqua, ColorScheme.light), ("dark", .darkAqua, .dark)] {
            let hosting = NSHostingView(rootView: ChoreModelsPreview(model: model).background(Color(nsColor: .windowBackgroundColor)).preferredColorScheme(scheme))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = hosting; window.appearance = NSAppearance(named: appearance)
            window.orderFront(nil)
            try? await Task.sleep(for: .milliseconds(800))
            hosting.layoutSubtreeIfNeeded(); hosting.displayIfNeeded()
            if let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: EvaluationOutput.url("/tmp/missioncontrol-chore-models-" + name + ".png"), options: .atomic)
            }
            window.close()
        }
        NSApp.terminate(nil)
    }
}
#endif
