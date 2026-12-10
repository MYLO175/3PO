import Foundation

/// Text and click routing for 3PO's notifications. Pure: no app state, AI, source read or approval.
/// Prose goes through `PAProse.display`, so internal aliases such as calendar_4 never appear.
struct ReviewNotificationContent: Equatable {
    var title: String
    var body: String
    var threadIdentifier: String
    var userInfo: [String: String]
    /// The notification's buttons: Review cards and questions offer Dismiss.
    var category: String? = nil
}

/// What a clicked notification refers to: the exact saved record and the account it belongs to.
struct ReviewNotificationTarget: Equatable {
    enum Kind: String { case suggestion, question, brief }
    var kind: Kind
    var recordID: String
    var registration: String
}

enum ReviewNotificationRoute: Equatable {
    /// Not one of 3PO's notifications, or a click on something other than the notification itself.
    case ignore
    /// Bring 3PO forward on the dashboard (the morning brief).
    case openDashboard
    /// Open Review; the card is gone or belongs to another account.
    case openReview
    /// Open Review and bring this exact card into view.
    case focusCard(String)
}

enum ReviewNotificationRules {
    static let kindKey = "missioncontrol.notification.kind"
    static let recordKey = "missioncontrol.notification.record"
    static let registrationKey = "missioncontrol.notification.registration"
    static let reviewThread = "missioncontrol-review"
    static let briefThread = "missioncontrol-brief"
    /// A Review card or question notification, which carries a Dismiss button.
    static let cardCategory = "missioncontrol.review.card"
    static let dismissAction = "missioncontrol.review.dismiss"
    static let bodyLimit = 120
    static let titleLimit = 80
    static let questionLimit = 160

    /// A Review suggestion: the card's own title, then "sender · one-line explanation".
    static func suggestion(recordID: String, registration: String, title: String, sender: String?, explanation: String) -> ReviewNotificationContent {
        let shownTitle = oneLine(PAProse.display(title), limit: titleLimit)
        let name = sender.map { oneLine($0, limit: 40) } ?? ""
        let text = oneLine(PAProse.display(explanation), limit: .max)
        let body = shorten(name.isEmpty ? text : text.isEmpty ? name : name + " · " + text, limit: bodyLimit)
        return .init(title: shownTitle.isEmpty ? "Review suggestion" : shownTitle, body: body, threadIdentifier: reviewThread,
                     userInfo: info(.suggestion, recordID: recordID, registration: registration), category: cardCategory)
    }

    /// A Review question shows the question itself.
    static func question(recordID: String, registration: String, question: String) -> ReviewNotificationContent {
        .init(title: "3PO has a question", body: oneLine(PAProse.display(question), limit: questionLimit), threadIdentifier: reviewThread,
              userInfo: info(.question, recordID: recordID, registration: registration), category: cardCategory)
    }

    /// The morning brief: its opening line, or a plain fallback.
    static func brief(day: String, registration: String, prose: String) -> ReviewNotificationContent {
        let line = oneLine(PAProse.display(prose), limit: bodyLimit)
        return .init(title: "Today’s brief is ready", body: line.isEmpty ? "Open 3PO to read it." : line, threadIdentifier: briefThread,
                     userInfo: info(.brief, recordID: day, registration: registration))
    }

    /// The title a standalone Review suggestion card shows (PATasksView), in the same order.
    static func cardTitle(targetTitle: String?, sourceTitle: String?, detailsTitle: String?, detailsLocation: String?) -> String {
        targetTitle ?? sourceTitle ?? detailsTitle ?? detailsLocation ?? "Review suggestion"
    }

    /// "Name <address>" shows as Name; a bare address stays as it is.
    static func senderName(_ sender: String) -> String {
        let value = sender.trimmingCharacters(in: .whitespaces)
        guard let open = value.firstIndex(of: "<"), value.hasSuffix(">") else { return value }
        let name = value[..<open].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
        return name.isEmpty ? String(value[value.index(after: open)..<value.index(before: value.endIndex)]) : name
    }

    static func info(_ kind: ReviewNotificationTarget.Kind, recordID: String, registration: String) -> [String: String] {
        [kindKey: kind.rawValue, recordKey: recordID, registrationKey: registration]
    }

    static func target(from userInfo: [AnyHashable: Any]) -> ReviewNotificationTarget? {
        guard let raw = userInfo[kindKey] as? String, let kind = ReviewNotificationTarget.Kind(rawValue: raw),
              let record = userInfo[recordKey] as? String, !record.isEmpty,
              let registration = userInfo[registrationKey] as? String else { return nil }
        return .init(kind: kind, recordID: record, registration: registration)
    }

    /// Where a click goes. `cardID` finds the card currently showing the exact record (nil when it has gone);
    /// it is only consulted for the account that is active now, so a click never switches account.
    static func route(_ target: ReviewNotificationTarget?, activeRegistration: String, cardID: (ReviewNotificationTarget) -> String?) -> ReviewNotificationRoute {
        guard let target else { return .ignore }
        if target.kind == .brief { return .openDashboard }
        guard target.registration == activeRegistration, let card = cardID(target) else { return .openReview }
        return .focusCard(card)
    }

    /// Collapses line breaks and runs of spaces, then shortens at a sentence or word boundary.
    static func oneLine(_ text: String, limit: Int) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return shorten(collapsed, limit: limit)
    }

    static func shorten(_ text: String, limit: Int) -> String {
        guard limit > 1, text.count > limit else { return text }
        let room = text.prefix(limit - 1)
        // Prefer ending on a whole sentence when one fills most of the space.
        if let end = room.lastIndex(where: { ".!?".contains($0) }), room.distance(from: room.startIndex, to: end) >= limit / 2 {
            return String(room[...end])
        }
        let cut = room.lastIndex(of: " ").map { room[..<$0] } ?? room
        return cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:·-–—")) + "…"
    }
}
