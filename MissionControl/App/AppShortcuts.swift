import AppIntents
import AppKit

/// Shortcuts, Spotlight and Siri actions. Each one opens 3PO; none makes an AI request,
/// sends a message or changes saved data beyond placing text in the unsent chat draft.
@MainActor enum AppShortcutBridge {
    /// The app's one dashboard model, set once at launch by `MissionControlApp`.
    static weak var model: DashboardModel?

    /// The system may run an action while 3PO is still starting; wait briefly for the model.
    static func current() async throws -> DashboardModel {
        for _ in 0..<50 {
            if let model, !model.storageOwnershipBlocked { return model }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw AppShortcutFailure.notReady
    }
    /// Shows the dashboard window if it was hidden or closed.
    static func showWindow() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && !$0.isFloatingPanel }), !window.isVisible || window.isMiniaturized {
            window.deminiaturize(nil); window.makeKeyAndOrderFront(nil)
        }
    }
    /// Puts text into the chat's message box and moves the cursor there. It is never sent: only a
    /// message the human sends themself counts as their request. Existing draft text is kept.
    static func placeInComposer(_ text: String, model: DashboardModel) {
        let question = ConversationRules.utf8Prefix(text.trimmingCharacters(in: .whitespacesAndNewlines), bytes: ConversationRules.promptByteLimit)
        model.openAssistantComposer()
        guard !question.isEmpty, let widget = model.workspace.selected.widgets.first(where: { $0.kind == .conversation }) else { return }
        // The same draft the chat tile shows: this account, this widget, the current chat.
        let registration = model.inference.activeID, conversation = model.assistant.feed?.chatSession?.id ?? model.assistant.feed?.id
        let existing = model.assistant.drafts.text(registration: registration, widget: widget.id, conversation: conversation)
        let combined = existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? question : existing + "\n\n" + question
        model.assistant.drafts.set(combined, registration: registration, widget: widget.id, conversation: conversation)
    }
}

enum AppShortcutFailure: Error, CustomLocalizedStringResourceConvertible {
    case notReady
    var localizedStringResource: LocalizedStringResource {
        switch self { case .notReady: return "3PO isn’t ready yet. Open it and try again." }
    }
}

struct AskThreePOIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask 3PO"
    static let description = IntentDescription("Opens 3PO and puts your question in the chat’s message box, ready for you to read and send. It is never sent for you.")
    static let openAppWhenRun = true
    @Parameter(title: "Question", inputOptions: String.IntentInputOptions(multiline: true))
    var question: String
    static var parameterSummary: some ParameterSummary { Summary("Ask 3PO \(\.$question)") }
    @MainActor func perform() async throws -> some IntentResult {
        let model = try await AppShortcutBridge.current()
        AppShortcutBridge.showWindow()
        AppShortcutBridge.placeInComposer(question, model: model)
        return .result()
    }
}

struct OpenReviewInboxIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Review inbox"
    static let description = IntentDescription("Opens 3PO on the Review inbox.")
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        let model = try await AppShortcutBridge.current()
        AppShortcutBridge.showWindow()
        model.workspace.showReviewInbox()
        return .result()
    }
}

struct TodaysBriefIntent: AppIntent {
    static let title: LocalizedStringResource = "Today’s brief"
    static let description = IntentDescription("Opens 3PO and returns today’s saved brief, if there is one. It never prepares a new brief.")
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let model = try await AppShortcutBridge.current()
        AppShortcutBridge.showWindow()
        // Only an already saved brief; no AI request starts here.
        guard let record = model.briefings.savedToday(model) else {
            return .result(value: "", dialog: "There’s no brief for today yet.")
        }
        let text = BriefingRules.displayProse(record)
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }
}

struct ThreePOShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskThreePOIntent(), phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) a question"], shortTitle: "Ask 3PO", systemImageName: "bubble.left")
        AppShortcut(intent: OpenReviewInboxIntent(), phrases: ["Open the \(.applicationName) Review inbox", "Show my \(.applicationName) Review inbox"], shortTitle: "Review inbox", systemImageName: "tray")
        AppShortcut(intent: TodaysBriefIntent(), phrases: ["Show today’s brief in \(.applicationName)", "\(.applicationName) today’s brief"], shortTitle: "Today’s brief", systemImageName: "sun.max")
    }
}
