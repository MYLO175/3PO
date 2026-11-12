import Foundation

/// How an email joined a Review item. Every link keeps its exact evidence.
enum ReviewMatterLinkKind: String, Codable, Sendable {
    case first            // the email that opened the item
    case thread           // same mail thread: In-Reply-To/References or Outlook conversation index
    case calendarInvite   // same calendar invite UID
    case senderSubject    // same sender address, same subject once Re:/Reminder:/Cancelled: prefixes are removed, within 72 hours
    case ai               // the assessment named this item's exact ID as the same matter
    case converted        // grouped once when Review items were introduced (sender + subject rule only)
    case split            // the human split it out of another item
    case putBack          // the human put a split email back
}

/// One email inside a Review item. The message snapshot and one-line assessment keep it
/// viewable after the 30-day summary cache prunes; no body text is stored.
struct ReviewMatterEmail: Codable, Identifiable, Sendable {
    var mailID: String
    var internetMessageID: String
    var accountID: String
    var sender: String
    var subject: String
    var received: Date
    var message: MailMessage?
    var summary: String
    var threadKeys: [String]
    var calendarUID: String?
    var link: ReviewMatterLinkKind
    var evidence: String
    var linkedAt: Date
    var id: String { mailID }

    init(message: MailMessage, headers: MailThreadHeaders, summary: String, link: ReviewMatterLinkKind, evidence: String, linkedAt: Date) {
        mailID = message.id
        internetMessageID = MailThreadHeaders.normalizedID(message.internetMessageID)
        accountID = message.accountID
        sender = message.sender
        subject = message.subject
        received = message.received
        self.message = message
        self.summary = String(summary.prefix(ReviewMatterLinking.lineLimit))
        threadKeys = headers.threadKeys
        calendarUID = headers.calendarUID
        self.link = link
        self.evidence = evidence
        self.linkedAt = linkedAt
    }
}

/// A Review item: one real-world matter (an interview, an application, a delivery problem)
/// that can hold several emails. Emails are linked by exact evidence or an exact item ID
/// returned by the assessment; never by title alone.
struct ReviewMatter: Codable, Identifiable, Sendable {
    var id: String
    var registration: String
    var title: String
    var state: String
    var emails: [ReviewMatterEmail]
    var created: Date
    /// When a further email last joined. Moves the item up and shows "Updated" until seen.
    var updatedAt: Date? = nil
    var seenAt: Date? = nil
    /// Emails the human split out of this item; they are never linked back automatically.
    var splitOut: [String]? = nil
    /// The item this one was split from, so it can be put back.
    var splitFrom: String? = nil

    var latestActivity: Date { emails.map(\.received).max() ?? created }
    var showsUpdate: Bool {
        guard emails.count > 1, let updatedAt else { return false }
        return seenAt.map { $0 < updatedAt } ?? true
    }
    func contains(_ mailID: String) -> Bool { emails.contains { $0.mailID == mailID } }
    func refuses(_ mailID: String) -> Bool { splitOut?.contains(mailID) == true }
}

struct ReviewMatterState: Codable, Sendable {
    var version = 1
    var matters: [ReviewMatter] = []
    /// Registrations whose open Review emails were grouped once, with the time.
    var converted: [String: Date] = [:]
}

/// What the assessment said about the email itself, independent of any item.
struct ReviewMatterAssessment: Sendable {
    /// Would this email be a Review card on its own (attention, worth reading, a follow-up date or kept in review)?
    var eligible: Bool
    /// The one-line assessment shown for the email.
    var line: String
}

struct ReviewMatterDeterministicLink: Equatable, Sendable {
    var matterID: String
    var kind: ReviewMatterLinkKind
    var evidence: String
}

/// Prepared before the assessment call: either a deterministic link, or a short list of
/// open items (with request-local aliases) for the model to choose from.
struct ReviewMatterLinkPlan {
    var deterministic: ReviewMatterDeterministicLink?
    /// Request alias (`item_0`) → exact matter ID.
    var aliases: [String: String] = [:]
    var rows: [[String: String]] = []
    var linkedAlias: String? = nil

    /// Extra assessment input. `openReviewItems` is always present (possibly empty), so the
    /// instructions stay one fixed text.
    var input: [String: Any] {
        var value: [String: Any] = ["openReviewItems": rows]
        if let linkedAlias, let row = rows.first(where: { $0["id"] == linkedAlias }) { value["linkedReviewItem"] = row }
        return value
    }
}

struct ReviewMatterDecision: Equatable, Sendable {
    enum Choice: Equatable, Sendable { case new, update(matterID: String) }
    var choice: Choice
    var title: String?
    var state: String?
}

enum ReviewMatterPlacement: Equatable, Sendable {
    case created(String)
    case linked(String, ReviewMatterLinkKind)
    case refreshed(String)
    case skipped
}

enum ReviewMatterFailure: LocalizedError, Equatable {
    case unknownItem, unknownEmail, lastEmail, notSplit, originGone, unreadable, readback
    var errorDescription: String? {
        switch self {
        case .unknownItem: "This Review item changed. Nothing was moved."
        case .unknownEmail: "That email is no longer in this Review item. Nothing was moved."
        case .lastEmail: "An item with one email has nothing to split."
        case .notSplit: "This item was not split from another one."
        case .originGone: "The item it came from no longer exists. It stays separate."
        case .unreadable: "Saved Review items could not be read; the original data is preserved and emails show one by one."
        case .readback: "Review items could not be saved and read back. Nothing was changed."
        }
    }
}

enum ReviewMatterLinking {
    static let subjectWindow: TimeInterval = 72 * 3600
    static let itemWindow: TimeInterval = 21 * 86400
    static let itemLimit = 12
    static let lineLimit = 240
    static let titleLimit = 90
    static let emailLimit = 40
    static let retention: TimeInterval = 60 * 86400

    /// Static, so the assessment prompt prefix stays cacheable. Appended to the email assessment instructions.
    static let instructions = "openReviewItems lists the human's current Review items. Each item is one real-world matter, such as a particular interview, application, order or request, and may already hold several emails. Also return reviewItem, an object: decision \"update\" with itemID set to the exact id of one openReviewItems entry when this email is about that same specific matter (the same event, application, order or request: a reminder, change, cancellation, reply or result for it), otherwise decision \"new\". The same sender or a similar topic alone is not the same matter. Never invent, alter or guess an itemID and never answer with a title; choose \"new\" when unsure. When linkedReviewItem is supplied the email is already linked to that item by exact evidence: return decision \"update\" with its id. Include title: the matter in a few words, with its date when one applies (for example \"Interview with Northwind, Fri 13 Nov\"), at most 90 characters. Include state: one short line giving the matter's latest state after this email (for example \"Cancelled; no new time yet\"), at most 160 characters. reviewItem is about grouping only and never changes attention, worthReading or any other field."

    // MARK: Normalisation

    /// The address inside `Name <address>`, lowercased; the whole value when there is none.
    static func senderAddress(_ sender: String) -> String {
        if let open = sender.lastIndex(of: "<"), let close = sender[open...].firstIndex(of: ">") {
            return sender[sender.index(after: open)..<close].trimmingCharacters(in: .whitespaces).lowercased()
        }
        return sender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    static func senderName(_ sender: String) -> String {
        if let open = sender.firstIndex(of: "<") {
            let name = sender[..<open].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
            if !name.isEmpty { return name }
        }
        return sender.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let replyPrefixes = ["re", "fw", "fwd", "aw", "wg", "sv", "vs", "antw", "tr"]
    private static let calendarPrefixes = ["updated invitation with note", "updated invitation", "invitation", "canceled event with note", "cancelled event with note", "canceled event", "cancelled event", "event canceled", "event cancelled", "accepted", "declined", "tentatively accepted", "tentative", "new time proposed", "updated event"]
    private static let changePrefixes = ["friendly reminder", "reminder", "updated", "update", "cancelled", "canceled", "cancellation", "rescheduled", "postponed", "action required", "urgent", "important"]

    /// Subject without reply/forward/reminder/update/cancel prefixes, bracketed tags or a
    /// calendar invite's trailing "@ date (address)", folded to lowercase words.
    static func normalizedSubject(_ subject: String) -> (text: String, prefixed: Bool) {
        var text = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        var prefixed = false, calendar = false
        let all = (calendarPrefixes + changePrefixes + replyPrefixes).sorted { $0.count > $1.count }
        var changed = true
        while changed {
            changed = false
            if text.hasPrefix("["), let close = text.firstIndex(of: "]"), text.distance(from: text.startIndex, to: close) < 40 {
                text = String(text[text.index(after: close)...]).trimmingCharacters(in: .whitespaces); changed = true; continue
            }
            let lower = text.lowercased()
            for prefix in all where lower.hasPrefix(prefix) {
                var rest = text.dropFirst(prefix.count)
                // Optional reply counters such as "Re[2]:" or "RE^3:".
                if rest.first == "[" || rest.first == "^" { rest = rest.drop { $0 == "[" || $0 == "^" || $0.isNumber || $0 == "]" } }
                let trimmed = rest.drop { $0 == " " }
                guard let mark = trimmed.first, [":", "：", "-", "–", "—"].contains(mark) else { continue }
                text = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                prefixed = true; changed = true
                if calendarPrefixes.contains(prefix) { calendar = true }
                break
            }
        }
        if calendar, let at = text.range(of: " @ ") { text = String(text[..<at.lowerBound]) }
        let words = text.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return (String(words).split(separator: " ").joined(separator: " "), prefixed)
    }
    /// Too short or generic to say anything about a matter ("Hi", "Update").
    static func meaningfulSubject(_ normalized: String) -> Bool {
        let words = normalized.split(separator: " ")
        return words.count >= 2 && words.reduce(0) { $0 + $1.count } >= 6
    }

    // MARK: Deterministic links (no AI)

    static func deterministicLink(message: MailMessage, headers: MailThreadHeaders, registration: String, matters: [ReviewMatter]) -> ReviewMatterDeterministicLink? {
        let usable = matters.filter { $0.registration == registration && !$0.refuses(message.id) }
        if let current = usable.first(where: { $0.contains(message.id) }), let member = current.emails.first(where: { $0.mailID == message.id }) {
            return .init(matterID: current.id, kind: member.link, evidence: "already in this item")
        }
        let own = MailThreadHeaders.normalizedID(message.internetMessageID)
        let keys = Set(headers.threadKeys)
        let subject = normalizedSubject(message.subject), address = senderAddress(message.sender)
        var best: (rank: Int, activity: Date, link: ReviewMatterDeterministicLink)?
        func offer(_ matter: ReviewMatter, _ kind: ReviewMatterLinkKind, _ rank: Int, _ evidence: String) {
            if let best, best.rank < rank || (best.rank == rank && best.activity >= matter.latestActivity) { return }
            best = (rank, matter.latestActivity, .init(matterID: matter.id, kind: kind, evidence: evidence))
        }
        for matter in usable {
            for member in matter.emails where member.mailID != message.id {
                let memberKeys = Set(member.threadKeys + (member.internetMessageID.isEmpty ? [] : [member.internetMessageID]))
                if let key = keys.intersection(memberKeys).sorted().first {
                    offer(matter, .thread, 0, "thread:" + key)
                } else if !own.isEmpty, member.threadKeys.contains(own) {
                    offer(matter, .thread, 0, "thread:" + own)
                } else if let uid = headers.calendarUID, uid == member.calendarUID {
                    offer(matter, .calendarInvite, 1, "calendar-uid:" + uid)
                } else if address.contains("@"), address == senderAddress(member.sender), abs(member.received.timeIntervalSince(message.received)) <= subjectWindow {
                    let other = normalizedSubject(member.subject)
                    let conflictingInvites = headers.calendarUID != nil && member.calendarUID != nil && headers.calendarUID != member.calendarUID
                    if !conflictingInvites, meaningfulSubject(subject.text), subject.text == other.text, subject.prefixed || other.prefixed {
                        offer(matter, .senderSubject, 2, "sender-subject:" + address + " · " + subject.text)
                    }
                }
            }
        }
        return best?.link
    }

    // MARK: AI contract

    /// Open items (and recently dismissed ones, which a genuinely new email may reopen) for the assessment.
    static func plan(message: MailMessage, headers: MailThreadHeaders, registration: String, matters: [ReviewMatter], dismissedMailIDs: Set<String>, now: Date) -> ReviewMatterLinkPlan {
        var plan = ReviewMatterLinkPlan()
        plan.deterministic = deterministicLink(message: message, headers: headers, registration: registration, matters: matters)
        let recent = matters.filter { matter in
            matter.registration == registration && !matter.refuses(message.id) && (matter.id == plan.deterministic?.matterID || matter.latestActivity >= now.addingTimeInterval(-itemWindow))
        }
        func open(_ matter: ReviewMatter) -> Bool { matter.emails.contains { !dismissedMailIDs.contains($0.mailID) } }
        let ordered = recent.sorted { a, b in
            if (a.id == plan.deterministic?.matterID) != (b.id == plan.deterministic?.matterID) { return a.id == plan.deterministic?.matterID }
            if open(a) != open(b) { return open(a) }
            if a.latestActivity != b.latestActivity { return a.latestActivity > b.latestActivity }
            return a.id < b.id
        }.prefix(itemLimit)
        let day = DateFormatter(); day.locale = Locale(identifier: "en_GB"); day.dateFormat = "EEE d MMM yyyy"
        for (index, matter) in ordered.enumerated() {
            let alias = "item_\(index)"
            plan.aliases[alias] = matter.id
            let latest = matter.emails.max { $0.received < $1.received }
            plan.rows.append([
                "id": alias,
                "title": matter.title,
                "state": matter.state,
                "emails": String(matter.emails.count),
                "latest": latest.map { senderName($0.sender) + " · " + day.string(from: $0.received) + " · " + $0.subject } ?? "",
                "status": open(matter) ? "open" : "dismissed"
            ])
            if matter.id == plan.deterministic?.matterID { plan.linkedAlias = alias }
        }
        return plan
    }

    /// Reads `reviewItem` from the assessment's JSON. Only an alias from this request's list counts;
    /// anything else (missing, unknown, a title) is a new matter.
    static func decision(_ response: String, plan: ReviewMatterLinkPlan) -> ReviewMatterDecision? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(response.utf8))) as? [String: Any],
              let item = object["reviewItem"] as? [String: Any] else { return nil }
        func line(_ key: String, _ limit: Int) -> String? {
            guard let raw = item[key] as? String else { return nil }
            let cleaned = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(String.init).joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : String(cleaned.prefix(limit))
        }
        var choice = ReviewMatterDecision.Choice.new
        if (item["decision"] as? String)?.lowercased() == "update", let alias = item["itemID"] as? String, let matterID = plan.aliases[alias] {
            choice = .update(matterID: matterID)
        }
        return .init(choice: choice, title: line("title", titleLimit), state: line("state", 160))
    }

    // MARK: Placement

    /// Pure: the new list of items after placing one assessed email. Existing membership is kept
    /// (a reassessment never moves an email); a deterministic link wins over the model's choice.
    static func place(_ matters: [ReviewMatter], message: MailMessage, headers: MailThreadHeaders, registration: String, assessment: ReviewMatterAssessment, plan: ReviewMatterLinkPlan, decision: ReviewMatterDecision?, now: Date, newID: () -> String = { UUID().uuidString }) -> ([ReviewMatter], ReviewMatterPlacement) {
        var matters = matters
        func choseUpdate(_ matterID: String) -> Bool { decision?.choice == .update(matterID: matterID) }
        if let index = matters.firstIndex(where: { $0.registration == registration && $0.contains(message.id) }) {
            let matterID = matters[index].id
            if let member = matters[index].emails.firstIndex(where: { $0.mailID == message.id }) {
                let old = matters[index].emails[member]
                var refreshed = ReviewMatterEmail(message: message, headers: headers, summary: assessment.line, link: old.link, evidence: old.evidence, linkedAt: old.linkedAt)
                // A read without headers keeps the evidence captured earlier.
                if headers.isEmpty { refreshed.threadKeys = old.threadKeys; refreshed.calendarUID = old.calendarUID }
                matters[index].emails[member] = refreshed
            }
            if choseUpdate(matterID) || plan.deterministic?.matterID == matterID, matters[index].emails.count > 1, let state = decision?.state { matters[index].state = state }
            if matters[index].emails.count == 1 { matters[index].state = decision?.state ?? assessment.line; if let title = decision?.title { matters[index].title = title } }
            return (matters, .refreshed(matterID))
        }
        var target: (String, ReviewMatterLinkKind, String)?
        if let link = plan.deterministic, matters.contains(where: { $0.id == link.matterID && $0.registration == registration && !$0.refuses(message.id) }) {
            target = (link.matterID, link.kind, link.evidence)
        } else if case .update(let matterID)? = decision?.choice, matters.contains(where: { $0.id == matterID && $0.registration == registration && !$0.refuses(message.id) }) {
            target = (matterID, .ai, "assessment chose " + (plan.aliases.first { $0.value == matterID }?.key ?? "item"))
        }
        if let (matterID, kind, evidence) = target, let index = matters.firstIndex(where: { $0.id == matterID }) {
            matters[index].emails.append(.init(message: message, headers: headers, summary: assessment.line, link: kind, evidence: evidence, linkedAt: now))
            matters[index].emails.sort { $0.received < $1.received }
            if matters[index].emails.count > emailLimit { matters[index].emails.removeFirst(matters[index].emails.count - emailLimit) }
            matters[index].state = choseUpdate(matterID) ? (decision?.state ?? assessment.line) : assessment.line
            if choseUpdate(matterID), let title = decision?.title { matters[index].title = title }
            matters[index].updatedAt = now
            return (matters, .linked(matterID, kind))
        }
        guard assessment.eligible else { return (matters, .skipped) }
        let id = newID()
        matters.append(.init(id: id, registration: registration, title: decision?.title ?? message.subject, state: decision?.state ?? assessment.line,
                             emails: [.init(message: message, headers: headers, summary: assessment.line, link: .first, evidence: "opened this item", linkedAt: now)], created: now))
        return (matters, .created(id))
    }

    // MARK: Human corrections

    /// Moves one email into an item of its own. The original item never takes it back automatically.
    static func split(_ matters: [ReviewMatter], matterID: String, mailID: String, registration: String, now: Date, newID: () -> String = { UUID().uuidString }) throws -> ([ReviewMatter], String) {
        var matters = matters
        guard let index = matters.firstIndex(where: { $0.id == matterID && $0.registration == registration }) else { throw ReviewMatterFailure.unknownItem }
        guard matters[index].emails.count > 1 else { throw ReviewMatterFailure.lastEmail }
        guard let member = matters[index].emails.firstIndex(where: { $0.mailID == mailID }) else { throw ReviewMatterFailure.unknownEmail }
        var email = matters[index].emails.remove(at: member)
        matters[index].splitOut = Array(Set((matters[index].splitOut ?? []) + [mailID])).sorted()
        if let latest = matters[index].emails.max(by: { $0.received < $1.received }), matters[index].emails.count == 1 { matters[index].state = latest.summary }
        email.link = .split; email.evidence = "split out by you"; email.linkedAt = now
        let id = newID()
        matters.append(.init(id: id, registration: registration, title: email.subject, state: email.summary, emails: [email], created: now, splitFrom: matterID))
        return (matters, id)
    }

    /// Undo for a split: the single email goes back to the item it came from.
    static func putBack(_ matters: [ReviewMatter], matterID: String, registration: String, now: Date) throws -> ([ReviewMatter], String) {
        var matters = matters
        guard let index = matters.firstIndex(where: { $0.id == matterID && $0.registration == registration }) else { throw ReviewMatterFailure.unknownItem }
        guard let originID = matters[index].splitFrom, matters[index].emails.count == 1 else { throw ReviewMatterFailure.notSplit }
        guard let origin = matters.firstIndex(where: { $0.id == originID && $0.registration == registration }) else { throw ReviewMatterFailure.originGone }
        var email = matters[index].emails[0]
        email.link = .putBack; email.evidence = "put back by you"; email.linkedAt = now
        matters[origin].emails.append(email)
        matters[origin].emails.sort { $0.received < $1.received }
        matters[origin].splitOut = matters[origin].splitOut?.filter { $0 != email.mailID }
        if matters[origin].splitOut?.isEmpty == true { matters[origin].splitOut = nil }
        matters.remove(at: index)
        return (matters, originID)
    }

    // MARK: One-time grouping of existing Review emails

    /// Groups the emails already open in Review, oldest first, with the sender + subject rule only
    /// (thread headers were never read for them). Every email gets an item, so the next
    /// assessment can link to it.
    static func convert(registration: String, emails: [(MailMessage, String)], existing: [ReviewMatter], now: Date, newID: () -> String = { UUID().uuidString }) -> [ReviewMatter] {
        var matters = existing
        for (message, line) in emails.sorted(by: { $0.0.received != $1.0.received ? $0.0.received < $1.0.received : $0.0.id < $1.0.id }) {
            guard !matters.contains(where: { $0.registration == registration && $0.contains(message.id) }) else { continue }
            if let link = deterministicLink(message: message, headers: .empty, registration: registration, matters: matters), let index = matters.firstIndex(where: { $0.id == link.matterID }) {
                matters[index].emails.append(.init(message: message, headers: .empty, summary: line, link: .converted, evidence: link.evidence, linkedAt: now))
                matters[index].emails.sort { $0.received < $1.received }
                matters[index].state = line
            } else {
                matters.append(.init(id: newID(), registration: registration, title: message.subject, state: line,
                                     emails: [.init(message: message, headers: .empty, summary: line, link: .converted, evidence: "existing Review email", linkedAt: now)], created: now))
            }
        }
        return matters
    }

    /// Items with no email received in 60 days are dropped; recent ones are kept whole.
    static func pruned(_ matters: [ReviewMatter], now: Date) -> [ReviewMatter] {
        matters.filter { $0.latestActivity >= now.addingTimeInterval(-retention) }
    }
}

// MARK: Inbox grouping (display only)

/// A Review card as the inbox already orders it: one email, its rank and received date.
struct ReviewItemCardInput: Sendable {
    var mailID: String
    var received: Date
    var rank: Int
}

/// One displayed Review item: the current cards it covers plus every email it holds.
struct ReviewItemGroup: Equatable, Sendable {
    var id: String
    var matterID: String?
    /// Emails that are Review cards right now, newest first. The first is the item's primary email.
    var cardMailIDs: [String]
    /// Every email in the item, newest first (cards, dismissed and quieter updates alike).
    var memberMailIDs: [String]
    var title: String?
    var state: String?
    var updated: Bool
    var latestActivity: Date
    var rank: Int
    var splitFrom: String?
    var emailCount: Int { memberMailIDs.count }
}

enum ReviewItemGrouping {
    /// One item per matter that has at least one current card; emails outside any item stay single.
    /// Ordered by the inbox's rank (actions first), then the most recent email in the item.
    static func groups(cards: [ReviewItemCardInput], matters: [ReviewMatter], registration: String) -> [ReviewItemGroup] {
        var owner: [String: ReviewMatter] = [:]
        for matter in matters where matter.registration == registration {
            for email in matter.emails {
                if let current = owner[email.mailID], current.latestActivity >= matter.latestActivity { continue }
                owner[email.mailID] = matter
            }
        }
        var order: [String] = [], members: [String: [ReviewItemCardInput]] = [:]
        for card in cards {
            let key = owner[card.mailID]?.id ?? "mail:" + card.mailID
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(card)
        }
        let byID = Dictionary(matters.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let groups = order.map { key -> ReviewItemGroup in
            let cards = members[key]!.sorted { $0.received != $1.received ? $0.received > $1.received : $0.mailID < $1.mailID }
            let latestCard = cards.map(\.received).max() ?? .distantPast, rank = cards.map(\.rank).min() ?? 0
            guard let matter = byID[key] else {
                return .init(id: cards[0].mailID, matterID: nil, cardMailIDs: cards.map(\.mailID), memberMailIDs: cards.map(\.mailID), title: nil, state: nil, updated: false, latestActivity: latestCard, rank: rank)
            }
            var memberIDs = matter.emails.sorted { $0.received != $1.received ? $0.received > $1.received : $0.mailID < $1.mailID }.map(\.mailID)
            for card in cards where !memberIDs.contains(card.mailID) { memberIDs.append(card.mailID) }
            let multiple = memberIDs.count > 1
            return .init(id: multiple ? matter.id : cards[0].mailID, matterID: matter.id, cardMailIDs: cards.map(\.mailID), memberMailIDs: memberIDs,
                         title: multiple ? matter.title : nil, state: multiple ? matter.state : nil, updated: matter.showsUpdate,
                         latestActivity: max(matter.latestActivity, latestCard), rank: rank, splitFrom: matter.splitFrom)
        }
        return groups.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.latestActivity != b.latestActivity { return a.latestActivity > b.latestActivity }
            return a.id < b.id
        }
    }
}
