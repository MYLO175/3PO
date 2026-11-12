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
    #if DEBUG
    /// `--lab-notifications`: a fictional Review count for the Dock and a fictional card lookup.
    var labCount: Int?
    @ObservationIgnored var labCardLookup: ((ReviewNotificationTarget) -> String?)?
    #endif

    private init() {
        dockBadgeEnabled = UserDefaults.standard.object(forKey: Self.dockBadgeKey) as? Bool ?? true
    }

    /// Called once from app start. Disposable validation runs keep the Dock and permission state untouched.
    func attach(_ model: DashboardModel) {
        self.model = model
        let arguments = ProcessInfo.processInfo.arguments
        guard !arguments.contains(where: { $0.hasPrefix("--validate") || $0.hasPrefix("--evaluation") || $0.hasPrefix("--render") || $0 == "--snapshot" }) else { return }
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

    /// The notification switch. Turning it on asks macOS once if it has never been asked.
    func setNotifications(_ enabled: Bool, model: DashboardModel) {
        model.heartbeat.notificationsEnabled = enabled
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

    // MARK: Clicks

    /// Brings 3PO forward on Review and the exact card. No AI, source read or approval.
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
        if case .focusCard(let card) = route { focus = .init(registration: model.inference.activeID, cardID: card) }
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
        sound = .default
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

/// The notification and Dock switches, with the real macOS permission state beside them.
struct NotificationSettingsRows: View {
    @Bindable var model: DashboardModel
    @Bindable private var coordinator = NotificationCoordinator.shared

    private var state: (text: String, symbol: String, colour: Color) {
        switch coordinator.authorization {
        case nil: return ("Checking with macOS…", "ellipsis.circle", .secondary)
        case .denied?: return ("Turned off in System Settings", "bell.slash", .orange)
        case .notDetermined?: return ("Not allowed yet", "bell.badge", .secondary)
        default: return coordinator.bannersOff ? ("Allowed, but banners are off in System Settings", "bell", .orange) : ("Allowed", "checkmark.circle.fill", .green)
        }
    }

    var body: some View {
        Group {
            Toggle(isOn: Binding(get: { model.heartbeat.notificationsEnabled }, set: { coordinator.setNotifications($0, model: model) })) {
                Text("Notify when review items are ready")
                Label(state.text, systemImage: state.symbol).foregroundStyle(state.colour)
            }
            if model.heartbeat.notificationsEnabled, coordinator.authorization == .denied || (coordinator.allowed && coordinator.bannersOff) {
                HStack {
                    Text("Notifications are switched off for 3PO in macOS.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Notifications Settings…") { coordinator.openSystemSettings() }.controlSize(.small)
                }
            } else if model.heartbeat.notificationsEnabled, coordinator.authorization == .notDetermined {
                HStack {
                    Text("macOS will ask once whether 3PO may notify you.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Allow Notifications…") { coordinator.requestPermission() }.controlSize(.small).disabled(coordinator.requesting)
                }
            }
            if let error = coordinator.requestError { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            Toggle("Show the Review count on the Dock icon", isOn: $coordinator.dockBadgeEnabled)
        }
        .task { await coordinator.refreshAuthorization() }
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
