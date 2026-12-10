import Foundation

/// What 3PO may notify about (Settings → Notifications, 10 December). Each kind has its own
/// switch. A switch nobody has touched follows the switch that covered it before the page
/// existed, so nothing starts or stops notifying just because the page arrived.
/// Pure reads and writes of saved switches: no macOS permission request, AI or source read.
enum NotificationKind: String, CaseIterable, Identifiable {
    /// A new Review item: something 3PO prepared from your sources.
    case reviewItems
    /// A question 3PO wants answered before it goes further.
    case reviewQuestions
    /// Today's brief is ready.
    case brief
    /// A chat request is waiting for your answer.
    case chatQuestions
    /// A chat request failed, only partly happened or couldn't be confirmed.
    case chatProblems

    var id: String { rawValue }

    /// Where the switch is saved. Review items keep the heartbeat's long-standing key.
    var key: String {
        switch self {
        case .reviewItems: "paHeartbeatNotifications"
        case .reviewQuestions: "notifyReviewQuestions"
        case .brief: "notifyTodaysBrief"
        case .chatQuestions: "notifyChatQuestions"
        case .chatProblems: "notifyChatProblems"
        }
    }

    /// The older switch this kind was part of, read while its own has never been set.
    var inheritedKey: String? {
        switch self {
        case .reviewItems, .brief: nil
        case .reviewQuestions: NotificationKind.reviewItems.key
        case .chatQuestions, .chatProblems: NotificationPreferences.legacyChatKey
        }
    }

    var title: String {
        switch self {
        case .reviewItems: "New Review items"
        case .reviewQuestions: "Questions from 3PO"
        case .brief: "Today’s brief is ready"
        case .chatQuestions: "Chat is waiting for your answer"
        case .chatProblems: "Chat couldn’t finish a request"
        }
    }

    var detail: String {
        switch self {
        case .reviewItems: "Something from your email or messages that 3PO thinks needs you. Click to open it, or dismiss it from the notification."
        case .reviewQuestions: "When 3PO needs a fact from you to prepare your brief or a suggestion."
        case .brief: "Once, when a set brief time prepares it."
        case .chatQuestions: "Only when you can’t see the reply, for example after closing quick ask."
        case .chatProblems: "A request failed, only part of it was done, or a save needs checking."
        }
    }
}

enum NotificationPreferences {
    /// The single chat switch of 8 December, now split in two.
    static let legacyChatKey = "chatAttentionNotifications"
    static let soundKey = "notificationSound"

    static func enabled(_ kind: NotificationKind, defaults: UserDefaults = .standard) -> Bool {
        if let own = defaults.object(forKey: kind.key) as? Bool { return own }
        if let inherited = kind.inheritedKey, let value = defaults.object(forKey: inherited) as? Bool { return value }
        return true
    }

    static func set(_ kind: NotificationKind, _ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: kind.key)
    }

    static func anyEnabled(defaults: UserDefaults = .standard) -> Bool {
        NotificationKind.allCases.contains { enabled($0, defaults: defaults) }
    }

    /// Notifications arrive with the standard sound unless this is off.
    static func sound(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: soundKey) as? Bool ?? true
    }
}
