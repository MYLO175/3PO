import Foundation

@main struct Checks {
    static func main() {
        let rules = ReviewNotificationRules.self

        // A suggestion uses the card title and "sender · explanation", without internal aliases.
        let suggestion = rules.suggestion(recordID: "rec-1", registration: "account-a", title: "Design studio moved to Thursday",
                                          sender: rules.senderName("Sam Patel <sam@example.invalid>"),
                                          explanation: "Move `calendar_4` to Thursday at 10:00 [mail_1].\nThe tutor asked for printed drafts.")
        precondition(suggestion.title == "Design studio moved to Thursday")
        precondition(suggestion.body.hasPrefix("Sam Patel · Move Calendar event to Thursday at 10:00."), suggestion.body)
        precondition(!suggestion.body.contains("calendar_4") && !suggestion.body.contains("mail_1") && !suggestion.body.contains("\n"))
        precondition(suggestion.body.count <= rules.bodyLimit)
        precondition(suggestion.threadIdentifier == rules.reviewThread)

        // Long explanations are cut at a sentence or a word, about 120 characters.
        let long = rules.suggestion(recordID: "rec-2", registration: "account-a", title: String(repeating: "Very long title ", count: 10), sender: "Alex",
                                    explanation: String(repeating: "word ", count: 80))
        precondition(long.body.count <= rules.bodyLimit && long.body.hasSuffix("…") && long.body.hasPrefix("Alex · word"), long.body)
        precondition(long.title.count <= rules.titleLimit && long.title.hasSuffix("…"))
        let sentence = rules.shorten("This first sentence is long enough to fill most of the space here. And then a second one keeps going past the limit.", limit: 80)
        precondition(sentence == "This first sentence is long enough to fill most of the space here.", sentence)
        precondition(rules.shorten("Short", limit: 120) == "Short")

        // No sender or no explanation still gives a tidy body; an empty title falls back.
        precondition(rules.suggestion(recordID: "r", registration: "a", title: "", sender: nil, explanation: "Only this.").body == "Only this.")
        precondition(rules.suggestion(recordID: "r", registration: "a", title: "  ", sender: "Sam", explanation: "").body == "Sam")
        precondition(rules.suggestion(recordID: "r", registration: "a", title: "  ", sender: "Sam", explanation: "").title == "Review suggestion")

        // Sender display matches Review's source line.
        precondition(rules.senderName("\"Sam Patel\" <sam@example.invalid>") == "Sam Patel")
        precondition(rules.senderName("<sam@example.invalid>") == "sam@example.invalid")
        precondition(rules.senderName("sam@example.invalid") == "sam@example.invalid")

        // Card title order matches the standalone Review card.
        precondition(rules.cardTitle(targetTitle: "Dentist", sourceTitle: "Re: dentist", detailsTitle: "Subject", detailsLocation: "Inbox") == "Dentist")
        precondition(rules.cardTitle(targetTitle: nil, sourceTitle: nil, detailsTitle: nil, detailsLocation: "Family on WhatsApp") == "Family on WhatsApp")
        precondition(rules.cardTitle(targetTitle: nil, sourceTitle: nil, detailsTitle: nil, detailsLocation: nil) == "Review suggestion")

        // A question shows the question.
        let question = rules.question(recordID: "q-1", registration: "account-a", question: "Should the essay draft go in the Dissertation project? [workspace_2]")
        precondition(question.body == "Should the essay draft go in the Dissertation project?", question.body)
        precondition(question.title == "3PO has a question" && question.threadIdentifier == rules.reviewThread)

        // The brief opens with its first line; empty prose falls back.
        precondition(rules.brief(day: "2026-11-09", registration: "a", prose: "Good morning. A light day.").body == "Good morning. A light day.")
        precondition(rules.brief(day: "2026-11-09", registration: "a", prose: "  ").body == "Open 3PO to read it.")

        // userInfo carries the exact record and account, and reads back.
        let info: [AnyHashable: Any] = suggestion.userInfo
        let target = rules.target(from: info)
        precondition(target == ReviewNotificationTarget(kind: .suggestion, recordID: "rec-1", registration: "account-a"))
        precondition(rules.target(from: [:]) == nil)
        precondition(rules.target(from: [rules.kindKey: "unknown", rules.recordKey: "x", rules.registrationKey: "a"]) == nil)
        precondition(rules.target(from: [rules.kindKey: "question", rules.recordKey: "", rules.registrationKey: "a"]) == nil)

        // Routing: the exact card when it is still there, otherwise just Review; never another account.
        var looked: [String] = []
        let lookup: (ReviewNotificationTarget) -> String? = { looked.append($0.recordID); return $0.recordID == "rec-1" ? "mail-card-9" : nil }
        precondition(rules.route(target, activeRegistration: "account-a", cardID: lookup) == .focusCard("mail-card-9"))
        precondition(rules.route(.init(kind: .suggestion, recordID: "gone", registration: "account-a"), activeRegistration: "account-a", cardID: lookup) == .openReview)
        looked = []
        precondition(rules.route(target, activeRegistration: "account-b", cardID: lookup) == .openReview)
        precondition(looked.isEmpty, "Another account's record is never looked up")
        precondition(rules.route(rules.target(from: question.userInfo), activeRegistration: "account-a", cardID: { $0.recordID == "q-1" ? "q-1" : nil }) == .focusCard("q-1"))
        precondition(rules.route(rules.target(from: rules.brief(day: "d", registration: "a", prose: "x").userInfo), activeRegistration: "a", cardID: lookup) == .openDashboard)
        precondition(rules.route(nil, activeRegistration: "a", cardID: lookup) == .ignore)

        print("PASS review notifications: card title, sender · explanation, alias-free prose, length limits, thread, exact record/account userInfo and click routing; fictional values only.")
    }
}
