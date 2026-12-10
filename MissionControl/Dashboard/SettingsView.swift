import SwiftUI
import ServiceManagement
import AppKit

/// Settings pages (16 November): grouped by what lives there, each with a coloured icon and a
/// header saying what the page is for. Raw values are saved in `settingsSelectedPage`;
/// `init(saved:)` also reads the names saved before the tidy.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General"
    case notifications = "Notifications"
    case appearance = "Appearance"
    case ai = "AI"
    case chat = "Chat"
    case heartbeat = "Heartbeat"
    case memory = "Memory"
    case sources = "Sources"
    case integrations = "Integrations"
    case usage = "Usage"
    case help = "Help"

    var id: String { rawValue }

    /// Sidebar groups, top to bottom; a group without a title has no heading.
    static let groups: [(title: String?, pages: [SettingsPage])] = [
        (nil, [.general, .notifications, .appearance]),
        ("Assistant", [.ai, .chat, .heartbeat, .memory]),
        ("Connections", [.sources, .integrations]),
        (nil, [.usage, .help]),
    ]

    /// Before 16 November: Connections held the AI provider, Assistant the chat options,
    /// Background the heartbeat, External assistants the MCP tools, and Context and Memory
    /// (shown as Learning) the two halves of what is now Memory.
    init(saved: String) {
        switch saved {
        case "Connections": self = .ai
        case "Assistant": self = .chat
        case "Background": self = .heartbeat
        case "External assistants": self = .integrations
        case "Context": self = .memory
        default: self = SettingsPage(rawValue: saved) ?? .general
        }
    }

    var title: String { self == .ai ? "AI Provider" : rawValue }

    var summary: String {
        switch self {
        case .general: "Starting 3PO and keeping it running."
        case .notifications: "What 3PO tells you about when you aren’t looking, and how."
        case .appearance: "Colours, light or dark, widgets, type and motion."
        case .ai: "Which AI 3PO uses, and the model for each kind of work."
        case .chat: "Your assistant’s name and instructions, quick ask, and what chat may look up."
        case .heartbeat: "What 3PO does on its own: regular checks, the Review inbox and Today’s brief."
        case .memory: "What 3PO knows about you, and what it may learn from."
        case .sources: "What 3PO can read: Calendar, Reminders, Mail, WhatsApp and weather."
        case .integrations: "Use your 3PO workspace from Claude Desktop or ChatGPT."
        case .usage: "How many AI calls 3PO has made, and what they were for."
        case .help: "How 3PO works, from heartbeats to memory."
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .notifications: "bell.badge.fill"
        case .appearance: "paintpalette.fill"
        case .ai: "sparkles"
        case .chat: "bubble.left.and.bubble.right.fill"
        case .heartbeat: "waveform.path.ecg"
        case .memory: "brain"
        case .sources: "tray.full.fill"
        case .integrations: "puzzlepiece.extension.fill"
        case .usage: "chart.bar.fill"
        case .help: "questionmark"
        }
    }

    var tint: Color {
        switch self {
        case .general, .help: .gray
        case .appearance: .indigo
        case .notifications: .cyan
        case .ai: .purple
        case .chat: .blue
        case .heartbeat: .red
        case .memory: .pink
        case .sources: .green
        case .integrations: .orange
        case .usage: .teal
        }
    }
}

/// The two halves of Settings → Memory.
enum SettingsMemoryTab: String, CaseIterable, Identifiable {
    case knows, learning
    var id: String { rawValue }
    var title: String { self == .knows ? "What 3PO knows" : "What it learns from" }
}

/// A white symbol on a coloured rounded square, as in System Settings.
struct SettingsIcon: View {
    let page: SettingsPage
    var size: CGFloat = 20
    var body: some View {
        Image(systemName: page.symbol)
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(page.tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The top of each page: its icon, name and what lives there.
private struct SettingsPageHeader: View {
    let page: SettingsPage
    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(page: page, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(page.title).font(.title2.weight(.semibold))
                Text(page.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 32)
        .padding(.top, 18)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct SettingsView: View {
    @Bindable var model: DashboardModel
    @AppStorage("settingsSelectedPage") private var savedPage = SettingsPage.general.rawValue
    @AppStorage("settingsMemoryTab") private var memoryTab = SettingsMemoryTab.knows
    @State private var enabled = SMAppService.mainApp.status == .enabled
    @State private var error: String?
    /// Instructions another page asked Memory to show; choosing Memory in the sidebar starts at the overview.
    @State private var contextFeature: ContextFeature?
    @Environment(\.openWindow) private var openWindow

    private var page: SettingsPage { SettingsPage(saved: savedPage) }

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                ForEach(Array(SettingsPage.groups.enumerated()), id: \.offset) { _, group in
                    if let title = group.title { Section(title) { rows(group.pages) } } else { Section { rows(group.pages) } }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 150, ideal: 180, max: 260)
            .navigationTitle("Settings")
            .accessibilityLabel("Settings sections")
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                SettingsPageHeader(page: page)
                content
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .accessibilityLabel("\(page.title) settings")
            // Memory's two halves and other pages link to each other in their descriptions.
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "missioncontrol-settings" else { return .systemAction }
                switch url.host {
                case "context": show(.memory, tab: .knows)
                case "learning": show(.memory, tab: .learning)
                default: return .discarded
                }
                return .handled
            })
        }
        .frame(minWidth: 780, minHeight: 620)
    }

    private func rows(_ pages: [SettingsPage]) -> some View {
        ForEach(pages) { page in
            Label { Text(page.title) } icon: { SettingsIcon(page: page) }.tag(page)
        }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .usage: AIUsageView(model: model)
        case .memory: memory
        default: form
        }
    }

    private var form: some View {
        Form {
            switch page {
            case .general: general
            case .notifications: NotificationSettingsRows(model: model)
            case .appearance: AppearanceSettings()
            case .ai: AIProviderSettings(model: model)
            case .chat:
                AssistantSourceSettings(model: model, assistant: model.assistant, page: .chat) { show(.memory, tab: .knows, feature: .assistant) }
                QuickAskSettings()
            case .heartbeat:
                AssistantSourceSettings(model: model, assistant: model.assistant, page: .heartbeat)
            case .sources:
                AssistantSourceSettings(model: model, assistant: model.assistant, page: .sources)
                WhatsAppSettings(service: model.whatsapp, registration: model.inference.activeID, heartbeatReviewEnabled: model.heartbeat.whatsappEnabled)
                WeatherSettings(weather: model.weather)
            case .integrations: MCPBridgeSettings(bridge: model.mcpBridge)
            case .help: PAHelpSections(model: model) { openWindow(id: "help") }
            case .usage, .memory: EmptyView()
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var general: some View {
        Section("Startup") {
            Toggle("Launch at login", isOn: $enabled).onChange(of: enabled) { _, value in
                do { if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; error = nil }
                catch { self.error = error.localizedDescription }
                enabled = SMAppService.mainApp.status == .enabled
                if SMAppService.mainApp.status == .requiresApproval { error = "Allow 3PO in System Settings → General → Login Items." }
            }
            Text("Closing the dashboard keeps the menu bar app running. Choose Quit to stop it.").font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.orange) }
        }
    }

    @ViewBuilder private var memory: some View {
        Picker("Memory", selection: memoryTabSelection) {
            ForEach(SettingsMemoryTab.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .frame(maxWidth: .infinity)
        .padding(.top, 6).padding(.bottom, 4)
        switch memoryTab {
        case .knows:
            ContextPagesView(model: model, registration: model.inference.activeID, feature: contextFeature, inSettings: true)
                .id(model.inference.activeID + (contextFeature?.rawValue ?? ""))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        case .learning:
            Form { AssistantSourceSettings(model: model, assistant: model.assistant, page: .learning) }
                .formStyle(.grouped)
        }
    }

    private func show(_ next: SettingsPage, tab: SettingsMemoryTab? = nil, feature: ContextFeature? = nil) {
        contextFeature = feature
        if let tab { memoryTab = tab }
        savedPage = next.rawValue
    }

    private var selection: Binding<SettingsPage?> {
        Binding(get: { page }, set: { next in
            guard let next, next != page else { return }
            show(next)
        })
    }

    /// Choosing a half by hand starts it at its overview.
    private var memoryTabSelection: Binding<SettingsMemoryTab> {
        Binding(get: { memoryTab }, set: { next in
            guard next != memoryTab else { return }
            show(.memory, tab: next)
        })
    }
}

struct PAHelpView:View {
    @Bindable var model:DashboardModel
    var body:some View {
        Form { PAHelpSections(model:model) }
            .formStyle(.grouped)
            .frame(minWidth:620,minHeight:560)
    }
}

struct PAHelpSections:View {
    @Bindable var model:DashboardModel
    var openHelpWindow:(()->Void)? = nil
    var body:some View {
        Group {
            Section("How 3PO works") {
                Text("Heartbeat: refresh enabled sources → review what matters → update your brief and Review inbox → you approve changes.").font(.headline)
                Text("The toolbar pulse button (⌘R) runs a heartbeat now. Refresh sources only (⌥⌘R) is in the Dashboard menu and uses no AI. Mail checks every five minutes while open; Calendar and Reminders react to native changes; connected WhatsApp receives messages continuously.").font(.callout)
                Text("Calendar, Reminders, Mail and WhatsApp refresh do not start inference. Reviews use only enabled sources and show partial coverage when history or access is limited.").font(.callout)
                Text("3PO does not send email or WhatsApp messages. Imported messages can inform a suggestion, but never authorise a Calendar or Reminders change.").font(.callout)
            }
            Section("Sources and memory") {
                Text("Calendar and Reminders use macOS access; Reminders is the to-do and shopping source of truth. Apple Mail is read-only. WhatsApp is optional and uses selected chats from its received-text cache; it is an unofficial linked-device connection and can be interrupted.").font(.callout)
                Text("Reading, brief inclusion, task suggestions, and context learning have separate controls. Missing cached content means the evidence is unavailable, not that it was deleted or completed. Saved source memories stay attributed and provisional until you confirm them.").font(.callout)
                Text("Only context permitted for the active account and selected chats can be used. Conversation learning is separate from source learning. Turning memory off stops its use in PA replies; it does not delete saved records.").font(.callout)
            }
            Section("Context pages and supporting facts") {
                Text("Collect → remember useful facts → connect them to your life and projects → recall what matters → keep it current.").font(.headline)
                Text("Open Context from the PA menu, Settings or Life map. The overview, project and topic pages sit alongside Working changes and editable feature instructions. Supporting facts and controls retains original evidence, corrections, history, a local recall preview and memory review. New PA replies expose Context details; older replies keep their original records.").font(.callout)
                Text("The PA keeps useful personal facts, preferences and relationships with their original evidence. It retrieves a bounded selection relevant to your question and Focus, rather than sending the whole notebook each time. Focus guides relevance; it never grants source access.").font(.callout)
                Text("Human corrections keep a version history. Retire sets human context aside without deleting evidence; Restore brings the same fact back. Resolve handles remembered commitments, while your projects and Apple reminders keep their own state. Unpinned organisation can be revisited after 30 days within the existing allowance; it never changes fact wording, confirms a belief or deletes one.").font(.callout)
                Text("Projects are durable parts of the same notebook. Exact saved bindings and memory links guide recall even after a project rename or a fact correction. Similar names alone are not an identity match. The Life map shows available facts and workspace anchors; inspect evidence and excluded records through Context → Supporting facts and controls.").font(.callout)
                Text("Life map items are your saved workspace entries. Open an area to see and browse its folders, projects, notes and work items separately from remembered concepts/facts. For a remembered commitment, Plan reports lets you explicitly connect accounts of the same plan; their evidence and uncertainty remain separate. Reported cancellation or completion does not update Calendar or Reminders.").font(.callout)
                Text("Learning is selective: conversation learning, optional source learning, organisation and optional weekly memory review share four automatic passes per day with a 30-minute cooldown. Receiving a message does not mean the AI has assessed it. Source learning shows baseline, waiting and assessed versions, and versions that left its bounded window.").font(.callout)
                Text("Calendar, Reminders and Mail have separate memory opt-ins in Settings → Memory → What it learns from. Calendar uses fresh 90-day orientation, Reminders uses incomplete items, and Mail uses exact retained quotes from recently assessed emails. Each pass is bounded. Existing content starts as a baseline; Review once explicitly assesses a small batch. Normal Refresh still makes no AI calls.").font(.callout)
                Text("Memory Review flags possible duplicates, conflicts and stale provisional assumptions. Weekly review is optional; Review now is explicit. You inspect/correct facts or choose a reversible retirement. Similar names never silently merge people or projects.").font(.callout)
                Text("New briefs and Tasks suggestions can use permitted source memories. Sources and coverage → Memory supplied shows the facts they received, with evidence. Changed facts, withdrawn access, revised email assessments or later WhatsApp replies can set advice aside. Refresh prepares the current brief using available sources.").font(.callout)
            }
            Section("Background review and usage") {
                Text(model.heartbeat.statusFor(model.inference.activeID)).font(.callout).foregroundStyle(.secondary)
                Text(model.emailSummaries.enabled ? "Incoming email assessment is on. It starts from new mail and coverage can be partial." : "Incoming email assessment is off.").font(.callout).foregroundStyle(.secondary)
                Text("Mail collection can continue without AI. A review can use multiple model calls; the advanced daily call cap applies to email and proactive communication review only. It is separate from your AI provider's plan availability.").font(.callout)
                Text("Mail accounts are reviewed independently after their arrival checks finish. Unavailable accounts keep their cache and pending work; their old emails and source memories do not enter the fresh comparison. Settings → Heartbeat shows which accounts were reviewed and which are waiting. Email assessment can continue while a Calendar/Reminders comparison is waiting. Source collection retries unavailable accounts. A failed heartbeat keeps completed work and checks fresh information at the next scheduled interval.").font(.callout)
                Text("Useful observations, missing plans and proposed date changes appear in Review inbox, without adding background messages to normal chat. A distinctive message can suggest changing an existing event or reminder even without a manual plan connection. The card shows the exact quote, proposed date and inferred connection. Approve applies that change; Dismiss leaves the original unchanged. View/edit opens the original item with the proposed change prefilled. Repeating items need an occurrence or series choice before approval. Ambiguous targets stay informational. There is no daily cap on useful inbox items.").font(.callout)
                Text("Open it from Dashboard → Open Review inbox or add the Review inbox widget. Settings → Heartbeat controls heartbeats, which review sources and update Today’s brief. Failed heartbeats try again at the next interval. Settings → Memory controls selective learning, organisation and optional weekly memory review. Delegated work resumes through Continue queue.").font(.callout)
                Text("3PO works while the app is running and the Mac is awake. Missed heartbeats catch up once on opening or waking. Interrupted foreground requests and queued work need explicit continuation; uncertain writes are never replayed automatically.").font(.callout)
                Link(model.inference.provider.usageLinkTitle,destination:model.inference.provider.usageURL)
            }
            if let openHelpWindow {
                Section { Button("Open Help in its own window",action:openHelpWindow) }
            }
        }
    }
}

/// Settings → Chat: the keyboard shortcut for the quick-ask pill.
struct QuickAskSettings: View {
    @AppStorage(QuickAskShortcut.key) private var saved = QuickAskShortcut.standard.rawValue
    var body: some View {
        Section("Quick ask") {
            Picker("Keyboard shortcut", selection: $saved) {
                ForEach(QuickAskShortcut.allCases) { Text($0.label).tag($0.rawValue) }
            }
            Text("Press it in any app to open a small message box for 3PO. It is the same chat as the dashboard: paste text or images, drop files, or use the mic, then press Return. Escape or clicking elsewhere hides it.").font(.caption).foregroundStyle(.secondary)
            if let problem = QuickAskController.shared.shortcutProblem { Text(problem).font(.caption).foregroundStyle(.orange) }
            Button("Open quick ask") { QuickAskController.shared.show() }
        }
    }
}
