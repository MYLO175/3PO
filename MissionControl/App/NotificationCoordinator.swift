import SwiftUI
import AppKit
import UserNotifications
import Observation

/// One-shot request to bring a Review card into view after a notification click.
/// Navigation only: it makes no AI or source request and approves nothing.
struct ReviewFocusRequest: Identifiable, Equatable {
    var id = UUID()
    var registration: String
    var cardID: String
    var created = Date.now
    /// A request nobody showed (Review not on screen) must not scroll a card much later.
    var isFresh: Bool { Date.now.timeIntervalSince(created) < 15 }
}

/// macOS notification permission, the Dock badge and notification clicks.
/// Permission is only ever requested from a visible switch or button, never at launch or from background work.
@MainActor @Observable final class NotificationCoordinator {
    static let shared = NotificationCoordinator()
    static let dockBadgeKey = "reviewDockBadge"

    private(set) var authorization: UNAuthorizationStatus?
    /// Allowed, but the human set the alert style to None in System Settings.
    private(set) var bannersOff = false
    private(set) var requestError: String?
    private(set) var requesting = false
    var dockBadgeEnabled: Bool { didSet { UserDefaults.standard.set(dockBadgeEnabled, forKey: Self.dockBadgeKey) } }
    var focus: ReviewFocusRequest?

    @ObservationIgnored private weak var model: DashboardModel?
    @ObservationIgnored private var openWindow: OpenWindowAction?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    @ObservationIgnored private var badgeStarted = false
    /// Chat notifications posted or waiting to post this run, by reply turn. Never saved.
    @ObservationIgnored private var chatAlerts: [UUID: ChatAlert] = [:]
    @ObservationIgnored private var chatPostingAllowed = false
    /// Whether the human can see a reply right now. The quick-ask lab points these at its own pill.
    @ObservationIgnored var pillVisible: () -> Bool = { QuickAskController.shared.visible }
    @ObservationIgnored var appActive: () -> Bool = { NSApp.isActive }
    #if DEBUG
    /// `--lab-notifications`: a fictional Review count for the Dock and a fictional card lookup.
    var labCount: Int?
    @ObservationIgnored var labCardLookup: ((ReviewNotificationTarget) -> String?)?
    /// Lab snapshot runs record what would be posted or withdrawn instead of asking macOS.
    @ObservationIgnored var labChatLog: ((String) -> Void)?
    /// `--lab-chat-attention` reminds sooner, so closing the pill on a question is quick to try.
    var labReminderDelay: TimeInterval?
    #endif

    private init() {
        dockBadgeEnabled = UserDefaults.standard.object(forKey: Self.dockBadgeKey) as? Bool ?? true
    }

    /// Called once from app start. Disposable validation runs keep the Dock and permission state untouched.
    func attach(_ model: DashboardModel) {
        self.model = model
        let arguments = ProcessInfo.processInfo.arguments
        guard !arguments.contains(where: { $0.hasPrefix("--validate") || $0.hasPrefix("--evaluation") || $0.hasPrefix("--render") || $0 == "--snapshot" }) else { return }
        chatPostingAllowed = true
        // Buttons a notification may carry. Registering them asks macOS for nothing.
        let dismiss = UNNotificationAction(identifier: ReviewNotificationRules.dismissAction, title: "Dismiss", options: [])
        UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: ReviewNotificationRules.cardCategory, actions: [dismiss], intentIdentifiers: [], options: [])])
        DispatchQueue.main.async { [self] in
            guard !badgeStarted else { return }
            badgeStarted = true
            trackBadge()
            // Reading the current permission is not asking for it.
            activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in await NotificationCoordinator.shared.refreshAuthorization() }
            }
        }
    }

    func setOpenWindow(_ action: OpenWindowAction) { openWindow = action }

    // MARK: Permission

    func refreshAuthorization() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let status = settings.authorizationStatus, banners = settings.alertStyle == .none
        authorization = status
        bannersOff = banners
    }

    /// Only from the human's own click on a switch or button.
    func requestPermission() {
        guard !requesting else { return }
        requesting = true
        Task {
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
                requestError = nil
            } catch {
                requestError = "macOS did not allow notifications: " + error.localizedDescription
            }
            await refreshAuthorization()
            requesting = false
        }
    }

    /// A notification switch. Turning one on asks macOS once if it has never been asked.
    func set(_ kind: NotificationKind, _ enabled: Bool, model: DashboardModel) {
        // Review items keep the heartbeat's own saved switch, so its settings restore still covers it.
        if kind == .reviewItems { model.heartbeat.notificationsEnabled = enabled } else { NotificationPreferences.set(kind, enabled) }
        guard enabled else { return }
        Task {
            if authorization == nil { await refreshAuthorization() }
            if authorization == .notDetermined { requestPermission() }
        }
    }

    func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        let candidates = ["x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=" + id, "x-apple.systempreferences:com.apple.Notifications-Settings.extension"]
        for value in candidates {
            if let url = URL(string: value), NSWorkspace.shared.open(url) { return }
        }
    }

    var allowed: Bool { authorization == .authorized || authorization == .provisional }

    // MARK: Dock badge

    /// Event-driven: re-reads the count only when something it depends on changes. No timer or polling.
    private func trackBadge() {
        let count = withObservationTracking { badgeCount() } onChange: {
            Task { @MainActor in NotificationCoordinator.shared.trackBadge() }
        }
        let label = count > 0 ? (count > 99 ? "99+" : String(count)) : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }

    private func badgeCount() -> Int {
        guard dockBadgeEnabled else { return 0 }
        #if DEBUG
        if let labCount { return labCount }
        #endif
        guard let model, !model.storageOwnershipBlocked else { return 0 }
        return model.reviewInboxPendingCount
    }

    // MARK: Chat requests that need you

    private struct ChatAlert { var conversation: UUID; var fires: Date? }

    /// A question has its own switch; failed, partial and unconfirmed requests share the other.
    func chatNotificationsEnabled(_ kind: ChatAttentionKind?) -> Bool {
        guard let kind else { return false }
        return NotificationPreferences.enabled(kind == .question ? .chatQuestions : .chatProblems)
    }

    /// A chat reply finished. One that asks a question, failed, only partly happened or couldn't be
    /// confirmed notifies at once when the human can't see it (pill closed, 3PO not in front).
    func chatFinished(_ outcome: AssistantTurnOutcome) {
        let kind = ChatAttentionRules.kind(phase: outcome.phase, mode: outcome.mode)
        guard ChatAttentionRules.notifiesOnFinish(kind, enabled: chatNotificationsEnabled(kind), pillVisible: pillVisible(), appActive: appActive()), let kind,
              chatAlerts[outcome.responseTurnID] == nil else { return }
        let target = ChatAttentionTarget(registration: outcome.registration, conversationID: outcome.conversationID, humanTurnID: outcome.humanTurnID, responseTurnID: outcome.responseTurnID)
        postChat(ChatAttentionRules.content(kind, target: target, question: outcome.question, reply: outcome.message, errors: outcome.errors), target: target, delay: nil)
    }

    /// The pill closed. If its last reply is a question nobody has answered, remind shortly afterwards.
    func quickAskHidden(since: Date) {
        guard chatNotificationsEnabled(.question), let model, !model.assistant.busy, let feed = model.assistant.feed, feed.accountID == model.inference.activeID else { return }
        let turns = feed.turns.map { ChatAttentionTurn(id: $0.id, role: $0.role, created: $0.created, content: $0.content, choices: $0.choices ?? []) }
        guard let (human, response) = ChatAttentionRules.unansweredQuestion(turns, since: since), chatAlerts[response.id] == nil else { return }
        let target = ChatAttentionTarget(registration: feed.accountID, conversationID: feed.id, humanTurnID: human.id, responseTurnID: response.id)
        var delay = ChatAttentionRules.questionReminderDelay
        #if DEBUG
        if let labReminderDelay { delay = labReminderDelay }
        #endif
        postChat(ChatAttentionRules.content(.question, target: target, question: nil, reply: response.content, errors: []), target: target, delay: delay)
    }

    /// The pill opened again: the human can see the question, so a reminder not yet shown is withdrawn.
    func quickAskShown() {
        let now = Date.now
        let waiting = chatAlerts.filter { ($0.value.fires ?? .distantPast) > now }.map(\.key)
        guard !waiting.isEmpty else { return }
        for id in waiting { chatAlerts[id] = nil }
        withdrawChat(waiting, delivered: false)
    }

    /// The human sent a message in this conversation, so its earlier chat notifications are out of date.
    func chatStarted(_ outcome: AssistantTurnOutcome) {
        let stale = chatAlerts.filter { $0.value.conversation == outcome.conversationID }.map(\.key)
        guard !stale.isEmpty else { return }
        for id in stale { chatAlerts[id] = nil }
        withdrawChat(stale, delivered: true)
    }

    /// Opens the pill on the exchange the notification is about, or the dashboard chat when the pill
    /// can't show it. Navigation only: nothing is sent, read or approved.
    func openChat(_ target: ChatAttentionTarget) {
        guard let model else { return }
        let assistant = model.assistant
        if target.registration == model.inference.activeID, let feed = assistant.feed, feed.id == target.conversationID,
           let created = feed.turns.first(where: { $0.id == target.humanTurnID })?.created,
           QuickAskController.shared.show(since: created) { return }
        NSApp.activate()
        if let openWindow { openWindow(id: "dashboard") }
        else { NSApp.windows.first { $0.canBecomeMain && !$0.isFloatingPanel }?.makeKeyAndOrderFront(nil) }
        model.openAssistantComposer()
    }

    /// Posts only after macOS has allowed it; never asks for permission itself.
    private func postChat(_ value: ReviewNotificationContent, target: ChatAttentionTarget, delay: TimeInterval?) {
        chatAlerts[target.responseTurnID] = .init(conversation: target.conversationID, fires: delay.map { Date.now.addingTimeInterval($0) })
        #if DEBUG
        if let labChatLog { labChatLog("post \(delay.map { "in \(Int($0)) s" } ?? "now"): \(value.title) | \(value.body)"); return }
        #endif
        guard chatPostingAllowed else { return }
        let identifier = ChatAttentionRules.identifier(target.responseTurnID)
        Task {
            await refreshAuthorization()
            guard allowed else { return }
            let trigger = delay.map { UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0), repeats: false) }
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: UNMutableNotificationContent(value), trigger: trigger))
        }
    }

    private func withdrawChat(_ responses: [UUID], delivered: Bool) {
        #if DEBUG
        if let labChatLog { labChatLog("withdraw \(responses.count) \(delivered ? "posted or waiting" : "waiting")"); return }
        #endif
        guard chatPostingAllowed else { return }
        let identifiers = responses.map(ChatAttentionRules.identifier)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        if delivered { center.removeDeliveredNotifications(withIdentifiers: identifiers) }
    }

    // MARK: Clicks

    /// Brings 3PO forward on Review and the exact card, and opens that item's page.
    /// No AI, source read or approval.
    func open(_ target: ReviewNotificationTarget?) {
        guard let model else { return }
        let route = ReviewNotificationRules.route(target, activeRegistration: model.inference.activeID) { self.cardID(for: $0, model: model) }
        guard route != .ignore else { return }
        NSApp.activate()
        if route != .openDashboard, !labActive, !model.workspace.readOnly, !model.workspace.selected.widgets.contains(where: { $0.kind == .tasks }) {
            model.workspace.showReviewInbox()
        }
        if let openWindow { openWindow(id: "dashboard") }
        else { NSApp.windows.first { $0.canBecomeMain && !$0.isFloatingPanel }?.makeKeyAndOrderFront(nil) }
        if case .focusCard(let card) = route {
            focus = .init(registration: model.inference.activeID, cardID: card)
            if let target, !labActive { openPage(target, model: model) }
        }
    }

    /// The item's own page (the Review sheet), as its Open button shows it. A question has no
    /// page: its card is brought into view instead.
    private func openPage(_ target: ReviewNotificationTarget, model: DashboardModel) {
        guard target.kind == .suggestion, target.registration == model.inference.activeID else { return }
        let inbox = model.reviewInbox
        if let item = inbox.items.first(where: { $0.discoveries.contains { $0.id == target.recordID } }) {
            model.reviewMatters.markSeen(item.group.matterID)
            model.openReviewSource(item.exploreCard.message)
        } else if let record = inbox.standaloneDiscoveries.first(where: { $0.id == target.recordID }) {
            let current = model.reviewRecords(model.reviewSource(record))
            model.openReviewConversation(current.isEmpty ? [record] : current)
        }
    }

    /// The notification's Dismiss button: the same reversible dismissal as the card's own, for the
    /// account that is active now. 3PO stays in the background; Undo is in Review as usual.
    func dismiss(_ target: ReviewNotificationTarget?) {
        guard let model, let target, target.registration == model.inference.activeID, !model.storageOwnershipBlocked, !model.writing else { return }
        let inbox = model.reviewInbox
        switch target.kind {
        case .question:
            if let question = inbox.questions.first(where: { $0.id == target.recordID }) { _ = model.briefings.resolveQuestion(question, model: model, answered: false) }
        case .suggestion:
            if let item = inbox.items.first(where: { $0.discoveries.contains { $0.id == target.recordID } }) { model.dismissReviewItem(item) }
            else if let record = inbox.standaloneDiscoveries.first(where: { $0.id == target.recordID }) { model.proactive.dismiss(record, model: model) }
        case .brief:
            break
        }
    }

    private var labActive: Bool {
        #if DEBUG
        return labCardLookup != nil
        #else
        return false
        #endif
    }

    private func cardID(for target: ReviewNotificationTarget, model: DashboardModel) -> String? {
        #if DEBUG
        if let labCardLookup { return labCardLookup(target) }
        #endif
        let inbox = model.reviewInbox
        switch target.kind {
        case .question:
            return inbox.questions.contains { $0.id == target.recordID } ? target.recordID : nil
        case .suggestion:
            if let item = inbox.items.first(where: { $0.discoveries.contains { $0.id == target.recordID } }) { return item.id }
            return inbox.standaloneDiscoveries.contains { $0.id == target.recordID } ? target.recordID : nil
        case .brief:
            return nil
        }
    }
}

@MainActor extension DashboardModel {
    /// The card's own title as Review shows it, then "sender · the suggestion's explanation".
    func reviewNotificationContent(_ record: PADiscovery) -> ReviewNotificationContent {
        if let item = reviewInbox.items.first(where: { $0.discoveries.contains { $0.id == record.id } }), let card = item.cards.first(where: { $0.discoveries.contains { $0.id == record.id } }) {
            return ReviewNotificationRules.suggestion(recordID: record.id, registration: record.registration, title: item.title.isEmpty ? "(No subject)" : item.title,
                                                      sender: ReviewNotificationRules.senderName(card.message.sender), explanation: record.message)
        }
        let details = preparedSourceDetails(record)
        let title = ReviewNotificationRules.cardTitle(targetTitle: record.proposedChange?.target.title ?? record.proposedRemoval?.target.title ?? record.proposedProjectChange?.task.title,
                                                      sourceTitle: record.sourceTitle, detailsTitle: details?.title, detailsLocation: details?.location)
        return ReviewNotificationRules.suggestion(recordID: record.id, registration: record.registration, title: title,
                                                  sender: details.map { ReviewNotificationRules.senderName($0.sender) }, explanation: record.message)
    }
}

extension UNMutableNotificationContent {
    convenience init(_ value: ReviewNotificationContent) {
        self.init()
        title = value.title
        body = value.body
        threadIdentifier = value.threadIdentifier
        userInfo = value.userInfo
        if let category = value.category { categoryIdentifier = category }
        sound = NotificationPreferences.sound() ? .default : nil
    }
}

/// Captures the app's window opener so a notification click can reopen a closed dashboard window.
struct NotificationWindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        let _ = NotificationCoordinator.shared.setOpenWindow(openWindow)
        CommandGroup(after: .windowArrangement) { EmptyView() }
    }
}

/// Settings → Notifications (10 December): one switch per thing 3PO can notify about, the real
/// macOS permission state, and how notifications arrive.
struct NotificationSettingsRows: View {
    @Bindable var model: DashboardModel
    @Bindable private var coordinator = NotificationCoordinator.shared
    @AppStorage(NotificationPreferences.soundKey) private var sound = true
    /// Bumped when a switch saved outside the observed model changes, so the page re-reads it.
    @State private var revision = 0

    private var state: (text: String, symbol: String, colour: Color) {
        switch coordinator.authorization {
        case nil: return ("Checking with macOS…", "ellipsis.circle", .secondary)
        case .denied?: return ("Turned off for 3PO in System Settings", "bell.slash", .orange)
        case .notDetermined?: return ("macOS hasn’t been asked yet", "bell.badge", .secondary)
        default: return coordinator.bannersOff ? ("Allowed, but banners are off in System Settings", "bell", .orange) : ("Allowed by macOS", "checkmark.circle.fill", .green)
        }
    }

    private func isOn(_ kind: NotificationKind) -> Bool {
        _ = revision
        return kind == .reviewItems ? model.heartbeat.notificationsEnabled : NotificationPreferences.enabled(kind)
    }

    private var anyOn: Bool { NotificationKind.allCases.contains(where: isOn) }

    private func row(_ kind: NotificationKind) -> some View {
        Toggle(isOn: Binding(get: { isOn(kind) }, set: { coordinator.set(kind, $0, model: model); revision += 1 })) {
            Text(kind.title)
            Text(kind.detail)
        }
    }

    var body: some View {
        Group {
            Section {
                HStack {
                    Label(state.text, systemImage: state.symbol).foregroundStyle(state.colour)
                    Spacer()
                    if anyOn, coordinator.authorization == .denied || (coordinator.allowed && coordinator.bannersOff) {
                        Button("Open Notifications Settings…") { coordinator.openSystemSettings() }.controlSize(.small)
                    } else if anyOn, coordinator.authorization == .notDetermined {
                        Button("Allow Notifications…") { coordinator.requestPermission() }.controlSize(.small).disabled(coordinator.requesting)
                    }
                }
                if let error = coordinator.requestError { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            }
            Section("Review inbox") {
                row(.reviewItems)
                row(.reviewQuestions)
            }
            Section("Chat") {
                row(.chatQuestions)
                row(.chatProblems)
            }
            Section("Today’s brief") {
                row(.brief)
            }
            Section("How they arrive") {
                Toggle("Play a sound", isOn: $sound)
                Toggle(isOn: $coordinator.dockBadgeEnabled) {
                    Text("Show the Review count on the Dock icon")
                    Text(dockCountLine).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .task { await coordinator.refreshAuthorization() }
    }
    /// Says what the count is now, so a missing badge can be told apart from an empty inbox.
    private var dockCountLine: String {
        let count = model.reviewInboxPendingCount
        let now = count == 0 ? "Nothing is waiting in Review now." : "\(count) waiting in Review now: questions, items and suggestions."
        return now + " If the Dock shows no number, turn on Badge app icon for 3PO in System Settings → Notifications."
    }
}

/// Takes a fresh focus request for this account, scrolls its card into view and highlights it briefly.
private struct ReviewFocusScroller: ViewModifier {
    var registration: String
    var proxy: ScrollViewProxy
    @Binding var highlighted: String?
    func body(content: Content) -> some View {
        content.onChange(of: NotificationCoordinator.shared.focus?.id, initial: true) {
            let coordinator = NotificationCoordinator.shared
            guard let request = coordinator.focus else { return }
            coordinator.focus = nil
            guard request.isFresh, request.registration == registration else { return }
            Task { @MainActor in
                // Let a page that has just been selected lay out first.
                try? await Task.sleep(for: .milliseconds(200))
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(request.cardID, anchor: .center) }
                highlighted = request.cardID
                try? await Task.sleep(for: .seconds(2))
                if highlighted == request.cardID { highlighted = nil }
            }
        }
    }
}

extension View {
    func reviewNotificationFocus(registration: String, proxy: ScrollViewProxy, highlighted: Binding<String?>) -> some View {
        modifier(ReviewFocusScroller(registration: registration, proxy: proxy, highlighted: highlighted))
    }
    /// A brief accent outline on the card a notification click opened.
    func reviewCardHighlight(_ on: Bool) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 2)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .opacity(on ? 1 : 0).allowsHitTesting(false)
        }
        .animation(.easeInOut(duration: 0.35), value: on)
    }
}
