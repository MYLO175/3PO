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

        chatAttention()
        print("PASS review notifications: card title, sender · explanation, alias-free prose, length limits, thread, exact record/account userInfo and click routing; fictional values only.")
    }

    /// Chat notifications (8 December): only ordinary chat that needs the human, only when they can't see it.
    static func chatAttention() {
        let chat = ChatAttentionRules.self
        // Which outcomes count: questions, failures, partial work and unconfirmed saves in ordinary chat.
        precondition(chat.kind(phase: "needsAnswer", mode: "conversation") == .question)
        precondition(chat.kind(phase: "failed", mode: "conversation") == .failed)
        precondition(chat.kind(phase: "partial", mode: "conversation") == .partial)
        precondition(chat.kind(phase: "uncertain", mode: "conversation") == .uncertain)
        precondition(chat.kind(phase: "completed", mode: "conversation") == nil, "Success stays silent")
        precondition(chat.kind(phase: "stopped", mode: "conversation") == nil, "A stop the human caused stays silent")
        precondition(chat.kind(phase: "failed", mode: "review") == nil && chat.kind(phase: "needsAnswer", mode: "setup") == nil, "Review and setup have their own places")

        // Only when the reply can't be seen, and only with the switch on.
        precondition(chat.notifiesOnFinish(.failed, enabled: true, pillVisible: false, appActive: false))
        precondition(!chat.notifiesOnFinish(.failed, enabled: true, pillVisible: true, appActive: false), "The pill shows it")
        precondition(!chat.notifiesOnFinish(.question, enabled: true, pillVisible: false, appActive: true), "3PO in front shows it")
        precondition(!chat.notifiesOnFinish(.question, enabled: false, pillVisible: false, appActive: false))
        precondition(!chat.notifiesOnFinish(nil, enabled: true, pillVisible: false, appActive: false))

        // Text: the question itself, or the reply's own explanation, as plain words on one line.
        let target = ChatAttentionTarget(registration: "account-a", conversationID: UUID(), humanTurnID: UUID(), responseTurnID: UUID())
        let asked = chat.content(.question, target: target, question: "What time should **Lab meeting** start?", reply: "Created reminder.\n\nWhat time should **Lab meeting** start?", errors: [])
        precondition(asked.title == "Waiting for your answer" && asked.body == "What time should Lab meeting start?", asked.body)
        precondition(asked.threadIdentifier == chat.thread)
        let fromReply = chat.content(.question, target: target, question: nil, reply: "Saved the first one.\n\nWhich `calendar_4` copy should I move?", errors: [])
        precondition(fromReply.body == "Which Calendar event copy should I move?", fromReply.body)
        let failed = chat.content(.failed, target: target, question: nil, reply: "I couldn't add **Trial event**:\n- the calendar is read-only", errors: ["raw error"])
        precondition(failed.title == "Couldn’t finish your request" && failed.body == "I couldn't add Trial event: the calendar is read-only", failed.body)
        precondition(chat.content(.failed, target: target, question: nil, reply: "  ", errors: ["", "Provider unavailable"]).body == "Provider unavailable")
        precondition(chat.content(.partial, target: target, question: nil, reply: "", errors: []).body == "Open 3PO to see what happened.")
        precondition(chat.content(.uncertain, target: target, question: nil, reply: "", errors: []).title == "A change needs checking")
        let long = chat.content(.failed, target: target, question: nil, reply: String(repeating: "word ", count: 80), errors: [])
        precondition(long.body.count <= chat.bodyLimit && long.body.hasSuffix("…"))
        precondition(!chat.plain("## Heading\n> quote\n- [ ] item `code` __bold__").contains(where: { "#>`_*".contains($0) }), chat.plain("## Heading\n> quote\n- [ ] item `code` __bold__"))

        // userInfo carries the exact exchange and account, reads back, and never parses as a Review target.
        let info: [AnyHashable: Any] = asked.userInfo
        precondition(chat.target(from: info) == target)
        precondition(ReviewNotificationRules.target(from: info) == nil, "A chat notification never routes to Review")
        precondition(chat.target(from: ReviewNotificationRules.question(recordID: "q", registration: "a", question: "x").userInfo) == nil)
        var broken = asked.userInfo; broken[chat.responseKey] = "not-a-uuid"
        precondition(chat.target(from: broken) == nil)
        precondition(chat.identifier(target.responseTurnID) == chat.identifierPrefix + target.responseTurnID.uuidString)

        // Closing the pill: its last message asked with answer buttons and nothing was sent since.
        let opened = Date(timeIntervalSince1970: 1_000)
        func turn(_ role: String, _ at: Double, choices: [String] = []) -> ChatAttentionTurn {
            .init(id: UUID(), role: role, created: Date(timeIntervalSince1970: at), content: role == "user" ? "Add a lab meeting" : "What time?", choices: choices)
        }
        let human = turn("user", 1_001), question = turn("assistant", 1_002, choices: ["10:00", "14:00"])
        let found = chat.unansweredQuestion([turn("user", 900), turn("assistant", 901, choices: ["Old"]), human, question], since: opened)
        precondition(found?.human == human && found?.response == question)
        precondition(chat.unansweredQuestion([human, question, turn("user", 1_003)], since: opened) == nil, "Answered")
        precondition(chat.unansweredQuestion([human, turn("assistant", 1_002)], since: opened) == nil, "A reply without answer buttons isn't waiting")
        precondition(chat.unansweredQuestion([turn("user", 900), turn("assistant", 901, choices: ["Old"])], since: opened) == nil, "Earlier than this opening of the pill")
        precondition(chat.unansweredQuestion([], since: opened) == nil)
        precondition(chat.questionReminderDelay >= 30, "Closing the pill on purpose doesn't buzz at once")
        print("PASS chat attention: question/failure/partial/uncertain only in ordinary chat, only when unseen, plain one-line text, exact exchange userInfo and pill-close detection; fictional values only.")

        // Settings → Notifications: one switch per kind; an untouched switch follows the one that covered it before.
        // Settings live at a path in this run's temporary folder: a bare suite name leaves a file in ~/Library/Preferences that removePersistentDomain empties but never deletes.
        let suite = FileManager.default.temporaryDirectory.appendingPathComponent("missioncontrol-notification-checks-" + UUID().uuidString).path
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(NotificationKind.allCases.allSatisfy { NotificationPreferences.enabled($0, defaults: defaults) }, "Everything is on until turned off")
        precondition(NotificationPreferences.sound(defaults: defaults))
        defaults.set(false, forKey: NotificationKind.reviewItems.key)
        precondition(!NotificationPreferences.enabled(.reviewItems, defaults: defaults) && !NotificationPreferences.enabled(.reviewQuestions, defaults: defaults), "Questions follow the old Review switch")
        precondition(NotificationPreferences.enabled(.brief, defaults: defaults) && NotificationPreferences.enabled(.chatQuestions, defaults: defaults), "Other kinds are untouched")
        NotificationPreferences.set(.reviewQuestions, true, defaults: defaults)
        precondition(NotificationPreferences.enabled(.reviewQuestions, defaults: defaults) && !NotificationPreferences.enabled(.reviewItems, defaults: defaults), "Its own switch wins once set")
        defaults.set(false, forKey: NotificationPreferences.legacyChatKey)
        precondition(!NotificationPreferences.enabled(.chatQuestions, defaults: defaults) && !NotificationPreferences.enabled(.chatProblems, defaults: defaults), "Both chat kinds follow the old chat switch")
        NotificationPreferences.set(.chatProblems, true, defaults: defaults)
        precondition(NotificationPreferences.enabled(.chatProblems, defaults: defaults) && !NotificationPreferences.enabled(.chatQuestions, defaults: defaults))
        NotificationPreferences.set(.brief, false, defaults: defaults)
        precondition(!NotificationPreferences.enabled(.brief, defaults: defaults) && NotificationPreferences.anyEnabled(defaults: defaults))
        precondition(NotificationPreferences.legacyChatKey == chat.defaultsKey, "The split chat switches inherit the 8 December key")
        let reviewCard = ReviewNotificationRules.suggestion(recordID: "r", registration: "a", title: "T", sender: nil, explanation: "E"), questionCard = ReviewNotificationRules.question(recordID: "q", registration: "a", question: "Q?")
        precondition(reviewCard.category == ReviewNotificationRules.cardCategory && questionCard.category == ReviewNotificationRules.cardCategory, "Review cards and questions carry Dismiss")
        precondition(ReviewNotificationRules.brief(day: "2026-12-10", registration: "a", prose: "Hello").category == nil, "The brief has no Dismiss")
        print("PASS notification switches: per-kind defaults, inherited older switches, own switch wins, Dismiss category on Review cards and questions only.")
    }
}
