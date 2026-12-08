import Foundation

/// A chat request that ended needing the human (8 December, human direction): a question it is
/// waiting on, or work that failed, only partly happened or could not be confirmed. When the human
/// can't see the reply, 3PO posts one macOS notification for it, so silence means it worked.
/// Pure rules: no app state, AI, source read or approval. Prose goes through `PAProse.display`.
enum ChatAttentionKind: String, Equatable, CaseIterable {
    case question, failed, partial, uncertain
}

/// What a clicked chat notification refers to: the exact exchange and the account it belongs to.
struct ChatAttentionTarget: Equatable {
    var registration: String
    var conversationID: UUID
    var humanTurnID: UUID
    var responseTurnID: UUID
}

/// The few facts about a chat turn these rules need, read from the saved conversation.
struct ChatAttentionTurn: Equatable {
    var id: UUID
    var role: String
    var created: Date?
    var content: String
    var choices: [String]
}

enum ChatAttentionRules {
    /// The Settings switch; on unless the human turns it off.
    static let defaultsKey = "chatAttentionNotifications"
    static let thread = "missioncontrol-chat"
    static let kindValue = "chat"
    static let conversationKey = "missioncontrol.notification.conversation"
    static let humanKey = "missioncontrol.notification.human"
    static let responseKey = "missioncontrol.notification.response"
    static let identifierPrefix = "missioncontrol-chat-"
    /// Closing the pill on an unanswered question reminds after this long, unless the pill is
    /// reopened or a message is sent first, so closing it on purpose doesn't buzz at once.
    static let questionReminderDelay: TimeInterval = 60
    static let bodyLimit = 160

    static func identifier(_ responseTurnID: UUID) -> String { identifierPrefix + responseTurnID.uuidString }

    /// Only ordinary chat (the pill or the dashboard); Review and profile setup have their own places.
    /// Completed and stopped requests stay silent.
    static func kind(phase: String, mode: String) -> ChatAttentionKind? {
        guard mode == "conversation" else { return nil }
        switch phase {
        case "needsAnswer": return .question
        case "failed": return .failed
        case "partial": return .partial
        case "uncertain": return .uncertain
        default: return nil
        }
    }

    /// A finished reply notifies only when the human can't see it: the pill is closed and 3PO is not
    /// the app in front (the dashboard chat and its Activity pill show it there).
    static func notifiesOnFinish(_ kind: ChatAttentionKind?, enabled: Bool, pillVisible: Bool, appActive: Bool) -> Bool {
        kind != nil && enabled && !pillVisible && !appActive
    }

    /// When the pill closes, the exchange still waiting for an answer: the pill's last message is a
    /// reply that asked with answer buttons, and nothing has been sent since. Nil otherwise.
    static func unansweredQuestion(_ turns: [ChatAttentionTurn], since: Date) -> (human: ChatAttentionTurn, response: ChatAttentionTurn)? {
        let shown = turns.filter { ($0.created ?? .distantPast) >= since }
        guard let last = shown.last, last.role == "assistant", !last.choices.isEmpty,
              let human = shown.last(where: { $0.role == "user" }) else { return nil }
        return (human, last)
    }

    static func title(_ kind: ChatAttentionKind) -> String {
        switch kind {
        case .question: return "Waiting for your answer"
        case .failed: return "Couldn’t finish your request"
        case .partial: return "Only part of your request was done"
        case .uncertain: return "A change needs checking"
        }
    }

    /// The question itself, or the reply's own explanation of what didn't happen, on one line.
    static func content(_ kind: ChatAttentionKind, target: ChatAttentionTarget, question: String?, reply: String, errors: [String]) -> ReviewNotificationContent {
        let asked = question.map(plain) ?? ""
        let explained = plain(reply)
        let body: String
        switch kind {
        case .question:
            // The reply is the receipts, then the question; its last paragraph is the question.
            body = !asked.isEmpty ? asked : plain(lastParagraph(reply))
        case .failed, .partial:
            body = !explained.isEmpty ? explained : errors.lazy.map(plain).first { !$0.isEmpty } ?? "Open 3PO to see what happened."
        case .uncertain:
            body = !explained.isEmpty ? explained : "3PO couldn’t confirm a save and won’t repeat it. Open 3PO to check."
        }
        return .init(title: title(kind), body: ReviewNotificationRules.shorten(body.isEmpty ? "Open 3PO to answer." : body, limit: bodyLimit),
                     threadIdentifier: thread, userInfo: info(target))
    }

    static func info(_ target: ChatAttentionTarget) -> [String: String] {
        [ReviewNotificationRules.kindKey: kindValue, ReviewNotificationRules.registrationKey: target.registration,
         conversationKey: target.conversationID.uuidString, humanKey: target.humanTurnID.uuidString, responseKey: target.responseTurnID.uuidString]
    }

    static func target(from userInfo: [AnyHashable: Any]) -> ChatAttentionTarget? {
        guard userInfo[ReviewNotificationRules.kindKey] as? String == kindValue,
              let registration = userInfo[ReviewNotificationRules.registrationKey] as? String, !registration.isEmpty,
              let conversation = (userInfo[conversationKey] as? String).flatMap(UUID.init(uuidString:)),
              let human = (userInfo[humanKey] as? String).flatMap(UUID.init(uuidString:)),
              let response = (userInfo[responseKey] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        return .init(registration: registration, conversationID: conversation, humanTurnID: human, responseTurnID: response)
    }

    /// Reply Markdown as plain words on one line: no emphasis marks, code ticks, headings or bullets.
    static func plain(_ text: String) -> String {
        let lines = PAProse.display(text).split(whereSeparator: \.isNewline).map { line -> String in
            var value = line.trimmingCharacters(in: .whitespaces)
            while let first = value.first, "#>".contains(first) { value.removeFirst(); value = value.trimmingCharacters(in: .whitespaces) }
            for marker in ["- [ ] ", "- [x] ", "- ", "* ", "• "] where value.hasPrefix(marker) { value.removeFirst(marker.count); break }
            return value
        }
        let joined = lines.filter { !$0.isEmpty }.joined(separator: " ")
        let stripped = ["**", "__", "`"].reduce(joined) { $0.replacingOccurrences(of: $1, with: "") }
        return ReviewNotificationRules.oneLine(stripped, limit: .max)
    }

    static func lastParagraph(_ text: String) -> String {
        text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.last { !$0.isEmpty } ?? text
    }
}
