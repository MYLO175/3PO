import Foundation

// MARK: The inbox's view of an item

/// One email row inside a Review item.
struct ReviewInboxItemEmail: Identifiable {
    var message: MailMessage
    var line: String
    /// The email's current card, when it is one right now.
    var card: ReviewInboxEmailCard?
    var dismissed: Bool
    var link: ReviewMatterLinkKind?
    var id: String { message.id }
}

/// One Review item as the inbox shows it: a matter with one or more emails.
struct ReviewInboxItemCard: Identifiable {
    var group: ReviewItemGroup
    /// The newest email that is a card right now; Feedback and the source line use it.
    var primary: ReviewInboxEmailCard
    /// Every current card in the item, newest first.
    var cards: [ReviewInboxEmailCard]
    /// Every email in the item, newest first.
    var emails: [ReviewInboxItemEmail]
    var id: String { group.id }
    var title: String { group.title ?? primary.message.subject }
    var explanation: String { group.state ?? (primary.summary.reason.isEmpty ? primary.summary.summary : primary.summary.reason) }
    var discoveries: [PADiscovery] { cards.flatMap(\.discoveries) }
    /// Explore opens the newest email with prepared suggestions, else the newest card.
    var exploreCard: ReviewInboxEmailCard { cards.first { $0.discoveries.contains { ProactiveReviewRules.hasSuggestedAction($0) } } ?? primary }
}

@MainActor extension DashboardModel {
    static func reviewMatterAssessment(_ summary: EmailSummary) -> ReviewMatterAssessment {
        .init(eligible: summary.dismissed != true && (summary.attention || summary.followUpDate != nil || summary.worthReading == true || summary.keepInReview == true),
              line: summary.reason.isEmpty ? summary.summary : summary.reason)
    }

    /// For the assessment: a deterministic link or the open items to choose from.
    func reviewMatterPlan(_ message: MailMessage, headers: MailThreadHeaders) -> ReviewMatterLinkPlan {
        let registration = inference.activeID
        let dismissed = Set(emailSummaries.records.filter { $0.registration == registration && $0.dismissed == true }.map(\.id))
        return reviewMatters.plan(message: message, headers: headers, registration: registration, dismissedMailIDs: dismissed)
    }

    /// After the assessment is saved. `response` is the assessment's own JSON (it may carry `reviewItem`).
    @discardableResult func placeReviewMatter(_ message: MailMessage, headers: MailThreadHeaders, summary: EmailSummary, plan: ReviewMatterLinkPlan, response: String?) -> ReviewMatterPlacement {
        guard summary.registration == inference.activeID else { return .skipped }
        convertReviewMattersIfNeeded()
        return reviewMatters.place(message: message, headers: headers, registration: summary.registration, assessment: Self.reviewMatterAssessment(summary), plan: plan, response: response)
    }

    /// The emails open in Review now, for the one-time grouping. Local records only.
    func convertReviewMattersIfNeeded(now: Date = .now) {
        let registration = inference.activeID
        guard reviewMatters.readable, reviewMatters.state.converted[registration] == nil, !registration.isEmpty else { return }
        let open: [(MailMessage, String)] = emailSummaries.records.compactMap { summary in
            guard summary.registration == registration, let message = summary.message ?? mailData.messages.first(where: { $0.id == summary.id }),
                  message.received >= now.addingTimeInterval(-ReviewMatterLinking.itemWindow) else { return nil }
            let assessment = Self.reviewMatterAssessment(summary)
            return assessment.eligible ? (message, assessment.line) : nil
        }
        do { try reviewMatters.convertIfNeeded(registration: registration, emails: open, now: now) }
        catch { reviewMatters.error = "Existing Review emails could not be grouped: " + error.localizedDescription }
    }

    /// Dismiss acknowledges the whole matter: every email in it, with one Undo.
    func dismissReviewItem(_ item: ReviewInboxItemCard) {
        let registration = inference.activeID
        let targets: [(String, String)] = item.emails.compactMap { email in
            guard !email.dismissed, let summary = emailSummaries.records.first(where: { $0.id == email.message.id && $0.registration == registration }) else { return nil }
            let message = summary.message ?? email.message
            return (summary.id, ReviewAcknowledgementRules.emailVersion(message, summary))
        }
        emailSummaries.dismiss(targets, model: self, expectedRegistration: registration)
    }

    func splitReviewEmail(_ email: ReviewInboxItemEmail, from item: ReviewInboxItemCard) {
        guard let matterID = item.group.matterID else { return }
        do { try reviewMatters.split(matterID: matterID, mailID: email.message.id, registration: inference.activeID); reviewMatters.error = nil }
        catch { reviewMatters.error = error.localizedDescription }
    }

    func putBackReviewItem(_ item: ReviewInboxItemCard) {
        guard let matterID = item.group.matterID else { return }
        do { try reviewMatters.putBack(matterID: matterID, registration: inference.activeID); reviewMatters.error = nil }
        catch { reviewMatters.error = error.localizedDescription }
    }

    /// Display only: groups the inbox's email cards into items. Saved records are not changed.
    func reviewItems(_ cards: [ReviewInboxEmailCard], saved: [(MailMessage, EmailSummary)]) -> [ReviewInboxItemCard] {
        let registration = inference.activeID
        let matters = reviewMatters.matters(registration)
        let inputs = cards.map { ReviewItemCardInput(mailID: $0.message.id, received: $0.message.received, rank: EmailHighlightRules.rank($0.summary, replied: $0.message.replied)) }
        let groups = ReviewItemGrouping.groups(cards: inputs, matters: matters, registration: registration)
        let cardByID = Dictionary(cards.map { ($0.message.id, $0) }, uniquingKeysWith: { first, _ in first })
        let savedByID = Dictionary(saved.map { ($0.0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let matterByID = Dictionary(matters.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return groups.compactMap { group in
            let current = group.cardMailIDs.compactMap { cardByID[$0] }
            guard let primary = current.first else { return nil }
            let matter = group.matterID.flatMap { matterByID[$0] }
            let emails = group.memberMailIDs.compactMap { id -> ReviewInboxItemEmail? in
                let member = matter?.emails.first { $0.mailID == id }
                if let card = cardByID[id] {
                    return .init(message: card.message, line: card.summary.reason.isEmpty ? card.summary.summary : card.summary.reason, card: card, dismissed: false, link: member?.link)
                }
                if let (message, summary) = savedByID[id] {
                    return .init(message: message, line: summary.reason.isEmpty ? summary.summary : summary.reason, card: nil, dismissed: summary.dismissed == true, link: member?.link)
                }
                guard let member, let message = member.message else { return nil }
                return .init(message: message, line: member.summary, card: nil, dismissed: false, link: member.link)
            }
            return .init(group: group, primary: primary, cards: current, emails: emails)
        }
    }
}

extension ReviewMatterLinkKind {
    /// Why an email is in the item, in ordinary words.
    var label: String {
        switch self {
        case .first: "Opened this item"
        case .thread: "Same mail thread"
        case .calendarInvite: "Same calendar invite"
        case .senderSubject: "Same sender and subject"
        case .ai: "Same matter, judged by 3PO"
        case .converted: "Grouped from earlier emails"
        case .split: "Split out by you"
        case .putBack: "Put back by you"
        }
    }
}
