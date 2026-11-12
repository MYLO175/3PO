import SwiftUI
import AppKit

/// One provider at a time: requests go to ChatGPT or Claude, each on its own plan.
struct AIProviderSettings: View {
    let model: DashboardModel
    @State private var confirmClaude: PAProvider?
    @State private var error: String?
    var body: some View {
        Section("AI provider") {
            Picker("Use", selection: Binding(get: { model.inference.provider }, set: choose)) {
                ForEach(PAProvider.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.pickerStyle(.segmented)
            Text("3PO's requests go to the provider you choose. ChatGPT and Claude use that account's plan; Claude API uses your own API key and its credits. Your saved data and permissions stay the same when you switch.").font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
        }
        .alert("Use Claude for 3PO?", isPresented: Binding(get: { confirmClaude != nil }, set: { if !$0 { confirmClaude = nil } })) {
            Button("Use Claude") { if let next = confirmClaude { select(next, confirmed: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The personal context you've allowed 3PO to use will be sent to Anthropic instead of OpenAI. Your saved data, memory and source permissions stay as they are.")
        }
        switch model.inference.provider {
        case .claudeCode: ClaudeConnectionView(connection: model.claude)
        case .claudeAPI: ClaudeAPIConnectionView(connection: model.claudeAPI)
        case .chatGPT: ChatGPTConnectionView(connection: model.chatGPT)
        }
        ChoreModelSettings(chores: model.inference.chores, provider: model.inference.provider, catalogue: catalogue,
                           mainModel: model.inference.selectedModel, email: model.emailSummaries)
    }
    private var catalogue: [PAModelOption] {
        switch model.inference.provider {
        case .claudeCode: ClaudeCodeConnection.models.map { .init(id: $0.id, name: $0.name) }
        case .claudeAPI: ClaudeAPIConnection.models.map { .init(id: $0.id, name: $0.name) }
        case .chatGPT: model.chatGPT.models.map { .init(id: $0.id, name: $0.name) }
        }
    }
    private func choose(_ next: PAProvider) {
        // One consent covers both Claude routes: either way the context goes to Anthropic.
        if next.usesAnthropic, UserDefaults.standard.object(forKey: ClaudeCodeConnection.Keys.consent) == nil { confirmClaude = next; return }
        select(next, confirmed: false)
    }
    private func select(_ next: PAProvider, confirmed: Bool) {
        do {
            try model.inference.select(next)
            if confirmed { UserDefaults.standard.set(Date(), forKey: ClaudeCodeConnection.Keys.consent) }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

struct ClaudeConnectionView: View {
    @Bindable var connection: ClaudeCodeConnection
    var body: some View {
        Section("Claude") {
            Text(connection.message).font(.callout).textSelection(.enabled).id(connection.message)
            if !connection.checked { ProgressView().controlSize(.small) }
            else if !connection.installed {
                Text("3PO reaches your Claude plan through Claude Code, Anthropic's free app. Install it once and 3PO does the rest.").font(.caption)
                HStack {
                    Button("Install Claude Code…") { open(connection.installScript) }
                    Button("Check again") { refresh() }
                }
                Text("Opens Terminal and runs Anthropic's official installer.").font(.caption).foregroundStyle(.secondary)
                Link("Installation help", destination: URL(string: "https://code.claude.com/docs/en/setup")!)
            } else if !connection.signedIn {
                HStack {
                    Button("Sign in with Claude…") { open(connection.signInScript) }
                    Button("Check again") { refresh() }
                }
                Text("Terminal opens Anthropic's own sign-in in your browser. 3PO never sees your Claude login. Claude Code needs a Pro or Max plan.").font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("Model", selection: $connection.selectedModel) {
                    ForEach(ClaudeCodeConnection.models) { Text($0.name).tag($0.id) }
                }.disabled(connection.busy)
                HStack {
                    Button("Check access · 1 request") { Task { await connection.checkAccess() } }.disabled(connection.busy)
                    Button("Check again") { refresh() }.disabled(connection.busy)
                    if connection.busy { ProgressView().controlSize(.small) }
                }
                if let plan = connection.plan { Text("Signed in · " + plan).font(.caption).foregroundStyle(.secondary) }
            }
            if connection.usagePaused { Text("Your Claude plan's usage limit was reached, so background AI is paused. Check access makes one source-free request.").font(.caption).foregroundStyle(.orange) }
            Link("See your Claude plan usage", destination: URL(string: "https://claude.ai/settings/usage")!)
            Text("Requests use your Claude plan's usage, with no API key or separate billing. Each request runs privately with no saved Claude Code session history.").font(.caption).foregroundStyle(.secondary)
        }
        .task { if !connection.checked { await connection.refresh() } }
    }
    private func refresh() { Task { await connection.refresh() } }
    private func open(_ make: () throws -> URL) {
        do { NSWorkspace.shared.open(try make()) } catch { connection.message = error.localizedDescription }
    }
}

/// Settings for the Claude API route: the person pastes their own key, which 3PO keeps
/// in the Keychain and never shows again.
struct ClaudeAPIConnectionView: View {
    @Bindable var connection: ClaudeAPIConnection
    @State private var draft = ""
    @State private var confirmRemove = false
    var body: some View {
        Section("Claude API") {
            Text(connection.message).font(.callout).textSelection(.enabled).id(connection.message)
            if !connection.keySaved {
                HStack {
                    SecureField("API key", text: $draft, prompt: Text("sk-ant-…")).textContentType(.password).onSubmit(save)
                    Button("Save key", action: save).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text("Create a key in the Claude Console and paste it here. 3PO stores it in your Mac's Keychain, sends it only to api.anthropic.com and never shows it again.").font(.caption).foregroundStyle(.secondary)
                Link("Open the Console's API keys page", destination: URL(string: "https://platform.claude.com/settings/keys")!)
            } else {
                Picker("Model", selection: $connection.selectedModel) {
                    ForEach(ClaudeAPIConnection.models) { Text($0.name).tag($0.id) }
                }.disabled(connection.busy)
                HStack {
                    Button("Check access · 1 request") { Task { await connection.checkAccess() } }.disabled(connection.busy)
                    Button("Remove key…") { confirmRemove = true }.disabled(connection.busy)
                    if connection.busy { ProgressView().controlSize(.small) }
                }
            }
            if connection.usagePaused { Text("This month's API credits are used up, so AI work is paused. Check access makes one source-free request once they refill.").font(.caption).foregroundStyle(.orange) }
            Link("See your API credits", destination: PAProvider.claudeAPI.usageURL)
            Text("Requests are paid from your Claude Console credits, not your Claude plan's usage. When the credits run out, requests stop; nothing is charged unless you have bought credits or turned on auto-reload in the Console. The Usage page here shows an estimated cost.").font(.caption).foregroundStyle(.secondary)
        }
        .confirmationDialog("Remove the API key from this Mac?", isPresented: $confirmRemove) {
            Button("Remove key", role: .destructive) { connection.removeKey() }
        } message: { Text("AI work through the Claude API stops until you paste a key again. The key itself stays valid in the Console until you delete it there.") }
    }
    private func save() { connection.saveKey(draft); draft = "" }
}
