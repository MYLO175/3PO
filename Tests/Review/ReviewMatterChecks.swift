import Foundation
import SwiftData

/// Review items (12 Nov): thread evidence parsing, deterministic links, the assessment's exact-ID
/// contract, placement, split/put back, display grouping with dismiss/reopen, and the one-time
/// conversion against disposable SwiftData storage. Fictional data only.
@main struct ReviewMatterChecks {
    @MainActor static func main() throws {
        var checks = 0
        func check(_ value: Bool, _ explanation: String) { precondition(value, explanation); checks += 1 }
        let formatter = ISO8601DateFormatter()
        let base = formatter.date(from: "2026-11-12T08:00:00Z")!
        func mail(_ id: String, sender: String = "Avery Lin <avery.lin@northwind.example>", subject: String, minutes: Double, internetID: String? = nil, account: String = "fictional-mail") throws -> MailMessage {
            let raw: [String: Any] = ["id": id, "accountID": account, "account": "Fictional Mail", "messageID": abs(id.hashValue % 100_000), "internetMessageID": internetID ?? "<\(id)@example.invalid>",
                                      "sender": sender, "subject": subject, "received": formatter.string(from: base.addingTimeInterval(minutes * 60)), "unread": true, "replied": false, "flagged": false]
            return try JSONDecoder().decode(MailMessage.self, from: JSONSerialization.data(withJSONObject: raw))
        }
        let owner = "fictional-registration"
        var ids = 0
        func nextID() -> String { ids += 1; return "matter-\(ids)" }
        let eligible = ReviewMatterAssessment(eligible: true, line: "Interview on Friday at 10:00.")

        // MARK: Thread headers
        let raw = "Message-ID: <b@example.invalid>\r\nIn-Reply-To: <A@Example.invalid>\r\nReferences: <root@example.invalid>\r\n <a@example.invalid>\r\nThread-Index: AQHXyZ0BcmFuZG9tZ3VpZGJ5dGVzMTIzNDU2Nzg5MA==\r\nSubject: Re: Interview\r\n\r\nBody that is not a header: <c@example.invalid>"
        let parsed = MailThreadHeaders.parse(rawHeaders: raw)
        check(parsed.inReplyTo == ["a@example.invalid"], "In-Reply-To is normalised and lowercased")
        check(parsed.references == ["root@example.invalid", "a@example.invalid"], "folded References are unfolded in order")
        check(parsed.conversationIndex?.count == 44, "Outlook Thread-Index keeps the 22-byte conversation root")
        check(!parsed.threadKeys.contains("c@example.invalid"), "body text after the header block is ignored")
        check(MailThreadHeaders.parse(rawHeaders: "Subject: hello\r\nReferences: not an id").isEmpty, "junk references give no evidence")
        let ics = "BEGIN:VCALENDAR\r\nMETHOD:CANCEL\r\nBEGIN:VEVENT\r\nUID:Fictional-UID-1@example.invalid\r\nSEQUENCE:2\r\nSUMMARY:Interview\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
        let base64Part = "Content-Type: text/calendar; method=CANCEL\r\nContent-Transfer-Encoding: base64\r\n\r\n" + Data(ics.utf8).base64EncodedString(options: .lineLength76Characters)
        let calendar = MailThreadHeaders.parse(rawHeaders: nil, calendarPart: base64Part)
        check(calendar.calendarUID == "fictional-uid-1@example.invalid" && calendar.calendarMethod == "CANCEL" && calendar.calendarSequence == 2, "base64 invite part gives UID, method and sequence")
        let qpPart = "Content-Type: text/calendar\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\nBEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:fictional-uid-=\r\n2@example.invalid\r\nEND:VEVENT\r\nEND:VCALENDAR"
        check(MailThreadHeaders.parse(rawHeaders: nil, calendarPart: qpPart).calendarUID == "fictional-uid-2@example.invalid", "quoted-printable soft line breaks are joined")
        let folded = "Content-Type: text/calendar\r\n\r\nBEGIN:VEVENT\r\nUID:fictional-\r\n uid-3@example.invalid\r\nEND:VEVENT"
        check(MailThreadHeaders.parse(rawHeaders: nil, calendarPart: folded).calendarUID == "fictional-uid-3@example.invalid", "folded iCalendar lines are unfolded")

        // MARK: Subjects
        let reminder = ReviewMatterLinking.normalizedSubject("Reminder: Interview with Northwind on Friday")
        check(reminder.text == "interview with northwind on friday" && reminder.prefixed, "reminder prefix is removed and noted")
        check(ReviewMatterLinking.normalizedSubject("RE[2]: Fwd: [Careers] Cancelled: Interview with Northwind on Friday").text == reminder.text, "stacked prefixes, counters and tags are removed")
        check(ReviewMatterLinking.normalizedSubject("Canceled event: Interview with Northwind on Friday @ Fri 13 Nov 2026 10am - 11am (GMT) (me@example.invalid)").text == reminder.text, "calendar invite date suffix is removed after a calendar prefix")
        check(ReviewMatterLinking.normalizedSubject("Meeting @ the library").text == "meeting the library", "an @ without a calendar prefix stays part of the subject")
        check(!ReviewMatterLinking.meaningfulSubject(ReviewMatterLinking.normalizedSubject("Re: Hi").text), "generic subjects never link")
        check(ReviewMatterLinking.senderAddress("Avery Lin <Avery.Lin@Northwind.example>") == "avery.lin@northwind.example", "sender address is extracted and lowercased")

        // MARK: Deterministic links
        let first = try mail("m-reminder", subject: "Reminder: Interview with Northwind on Friday", minutes: 0, internetID: "<a@example.invalid>")
        var (matters, opened) = ReviewMatterLinking.place([], message: first, headers: .empty, registration: owner, assessment: eligible, plan: .init(), decision: nil, now: base, newID: nextID)
        check(opened == .created("matter-1") && matters.count == 1 && matters[0].title == first.subject, "a first eligible email opens an item titled by its subject")
        let reply = try mail("m-reply", sender: "Someone Else <other@example.invalid>", subject: "Something unrelated", minutes: 30)
        let replyLink = ReviewMatterLinking.deterministicLink(message: reply, headers: parsed, registration: owner, matters: matters)
        check(replyLink?.kind == .thread && replyLink?.matterID == "matter-1" && replyLink?.evidence == "thread:a@example.invalid", "a reply to an item's email links by thread whatever its sender or subject")
        check(ReviewMatterLinking.deterministicLink(message: reply, headers: parsed, registration: "other-registration", matters: matters) == nil, "another registration's items are never linked")
        let sameSender = try mail("m-cancelled", subject: "Cancelled: Interview with Northwind on Friday", minutes: 60)
        check(ReviewMatterLinking.deterministicLink(message: sameSender, headers: .empty, registration: owner, matters: matters)?.kind == .senderSubject, "same sender and same subject after a Cancelled prefix links within 72 hours")
        let late = try mail("m-late", subject: "Cancelled: Interview with Northwind on Friday", minutes: 73 * 60)
        check(ReviewMatterLinking.deterministicLink(message: late, headers: .empty, registration: owner, matters: matters) == nil, "outside 72 hours the subject rule does not link")
        let otherSender = try mail("m-other", sender: "Mallory <mallory@other.example>", subject: "Cancelled: Interview with Northwind on Friday", minutes: 60)
        check(ReviewMatterLinking.deterministicLink(message: otherSender, headers: .empty, registration: owner, matters: matters) == nil, "a different sender never links by subject")
        let shipped1 = try mail("m-ship-1", sender: "Shop <orders@shop.example>", subject: "Your order has shipped", minutes: 0)
        let shipped2 = try mail("m-ship-2", sender: "Shop <orders@shop.example>", subject: "Your order has shipped", minutes: 20)
        let (shipMatters, _) = ReviewMatterLinking.place([], message: shipped1, headers: .empty, registration: owner, assessment: eligible, plan: .init(), decision: nil, now: base, newID: nextID)
        check(ReviewMatterLinking.deterministicLink(message: shipped2, headers: .empty, registration: owner, matters: shipMatters) == nil, "identical repeated subjects without a reply/change prefix are left to the assessment")
        let inviteA = MailThreadHeaders(calendarUID: "uid-a@example.invalid"), inviteB = MailThreadHeaders(calendarUID: "uid-b@example.invalid")
        let (inviteMatters, _) = ReviewMatterLinking.place([], message: try mail("m-inv-1", sender: "Calendar <calendar@example.invalid>", subject: "Invitation: Weekly sync @ Mon", minutes: 0), headers: inviteA, registration: owner, assessment: eligible, plan: .init(), decision: nil, now: base, newID: nextID)
        let inviteCancel = try mail("m-inv-2", sender: "Calendar Robot <robot@example.invalid>", subject: "Canceled event: Weekly sync", minutes: 10)
        check(ReviewMatterLinking.deterministicLink(message: inviteCancel, headers: inviteA, registration: owner, matters: inviteMatters)?.kind == .calendarInvite, "same invite UID links across senders")
        let otherInvite = try mail("m-inv-3", sender: "Calendar <calendar@example.invalid>", subject: "Canceled event: Weekly sync @ Tue", minutes: 10)
        check(ReviewMatterLinking.deterministicLink(message: otherInvite, headers: inviteB, registration: owner, matters: inviteMatters) == nil, "different invite UIDs block the subject rule")

        // MARK: Assessment contract
        let notice = try mail("m-notice", sender: "Northwind Careers <careers@northwind.example>", subject: "Update about your application", minutes: 61)
        let plan = ReviewMatterLinking.plan(message: notice, headers: .empty, registration: owner, matters: matters + shipMatters, dismissedMailIDs: ["m-ship-1"], now: base.addingTimeInterval(3600))
        check(plan.deterministic == nil && plan.rows.count == 2 && plan.aliases.count == 2, "without exact evidence the assessment gets every recent item")
        check(plan.rows[0]["status"] == "open" && plan.rows[1]["status"] == "dismissed" && plan.aliases[plan.rows[0]["id"]!] == "matter-1", "open items come first; fully dismissed items stay listed so a new email can reopen them")
        check((plan.input["openReviewItems"] as? [[String: String]])?.count == 2 && plan.input["linkedReviewItem"] == nil, "input carries the list and no linked item")
        check(ReviewMatterLinking.plan(message: notice, headers: .empty, registration: owner, matters: matters, dismissedMailIDs: [], now: base.addingTimeInterval(22 * 86400)).rows.isEmpty, "items quiet for 21 days are not offered")
        let linkedPlan = ReviewMatterLinking.plan(message: sameSender, headers: .empty, registration: owner, matters: matters + shipMatters, dismissedMailIDs: [], now: base)
        check(linkedPlan.deterministic?.matterID == "matter-1" && linkedPlan.linkedAlias == "item_0" && (linkedPlan.input["linkedReviewItem"] as? [String: String])?["id"] == "item_0", "a deterministic link is named to the assessment as linkedReviewItem")
        let many = (0..<20).map { index in ReviewMatter(id: "bulk-\(index)", registration: owner, title: "Bulk \(index)", state: "", emails: [], created: base) }
        check(ReviewMatterLinking.plan(message: notice, headers: .empty, registration: owner, matters: many, dismissedMailIDs: [], now: base).rows.count == 12, "at most 12 items are offered")
        func response(_ item: String) -> String { #"{"summary":"x","attention":true,"reviewItem":"# + item + "}" }
        check(ReviewMatterLinking.decision(response(#"{"decision":"update","itemID":"item_0","title":"Interview with Northwind, Fri 13 Nov","state":"Cancelled; no new time yet"}"#), plan: plan) == .init(choice: .update(matterID: "matter-1"), title: "Interview with Northwind, Fri 13 Nov", state: "Cancelled; no new time yet"), "an exact alias maps to the exact item ID")
        check(ReviewMatterLinking.decision(response(#"{"decision":"update","itemID":"item_9"}"#), plan: plan)?.choice == .new, "an unknown alias is a new matter")
        check(ReviewMatterLinking.decision(response(#"{"decision":"update","itemID":"Reminder: Interview with Northwind on Friday"}"#), plan: plan)?.choice == .new, "a title is never accepted as an item ID")
        check(ReviewMatterLinking.decision(response(#"{"decision":"update","itemID":"matter-1"}"#), plan: plan)?.choice == .new, "a raw stored ID is not an alias from this request")
        check(ReviewMatterLinking.decision(#"{"summary":"x"}"#, plan: plan) == nil && ReviewMatterLinking.decision("not json", plan: plan) == nil, "missing reviewItem gives no decision")
        let long = ReviewMatterLinking.decision(response(#"{"decision":"new","title":""# + String(repeating: "t", count: 200) + #"","state":"line\nbreak"}"#), plan: plan)
        check(long?.title?.count == 90 && long?.state == "linebreak", "title is capped and control characters removed")
        check(ReviewMatterLinking.instructions.contains("Never invent, alter or guess an itemID"), "instructions forbid invented IDs")

        // MARK: The interview: a reminder, then three cancellations a minute apart
        let inviteCancellation = try mail("m-cancel-invite", sender: "Northwind Calendar <calendar@northwind.example>", subject: "Canceled event: Northwind interview @ Fri 13 Nov 10:00", minutes: 120)
        var stepPlan = ReviewMatterLinking.plan(message: inviteCancellation, headers: MailThreadHeaders(calendarUID: "uid-interview@example.invalid"), registration: owner, matters: matters, dismissedMailIDs: [], now: base)
        var placement: ReviewMatterPlacement
        (matters, placement) = ReviewMatterLinking.place(matters, message: inviteCancellation, headers: MailThreadHeaders(calendarUID: "uid-interview@example.invalid"), registration: owner, assessment: eligible, plan: stepPlan,
                                                          decision: ReviewMatterLinking.decision(response(#"{"decision":"update","itemID":"item_0","title":"Interview with Northwind, Fri 13 Nov","state":"Cancelled by invite; no new time yet"}"#), plan: stepPlan), now: base.addingTimeInterval(7200), newID: nextID)
        check(placement == .linked("matter-1", .ai) && matters.count == 1 && matters[0].emails.count == 2, "the invite cancellation joins the item by the assessment's exact ID")
        check(matters[0].title == "Interview with Northwind, Fri 13 Nov" && matters[0].state == "Cancelled by invite; no new time yet" && matters[0].showsUpdate, "the item takes the latest state and is marked updated")
        let cancelledNotice = try mail("m-cancel-notice", subject: "Cancelled: Interview with Northwind on Friday", minutes: 121)
        stepPlan = ReviewMatterLinking.plan(message: cancelledNotice, headers: .empty, registration: owner, matters: matters, dismissedMailIDs: [], now: base)
        (matters, placement) = ReviewMatterLinking.place(matters, message: cancelledNotice, headers: .empty, registration: owner, assessment: eligible, plan: stepPlan,
                                                          decision: ReviewMatterLinking.decision(response(#"{"decision":"new","title":"Cancelled interview","state":"Interview cancelled"}"#), plan: stepPlan), now: base.addingTimeInterval(7260), newID: nextID)
        check(placement == .linked("matter-1", .senderSubject) && matters.count == 1, "the deterministic sender + subject link wins over the assessment's 'new'")
        check(matters[0].title == "Interview with Northwind, Fri 13 Nov" && matters[0].state == eligible.line, "a link the assessment did not confirm keeps the title and shows the email's own line")
        let plainNotice = try mail("m-cancel-plain", subject: "Your interview", minutes: 122)
        stepPlan = ReviewMatterLinking.plan(message: plainNotice, headers: .empty, registration: owner, matters: matters, dismissedMailIDs: [], now: base)
        (matters, placement) = ReviewMatterLinking.place(matters, message: plainNotice, headers: .empty, registration: owner, assessment: ReviewMatterAssessment(eligible: false, line: "Your interview has been cancelled."), plan: stepPlan,
                                                          decision: ReviewMatterLinking.decision(response(#"{"decision":"update","itemID":"item_0","state":"Cancelled; no new time yet"}"#), plan: stepPlan), now: base.addingTimeInterval(7320), newID: nextID)
        check(placement == .linked("matter-1", .ai) && matters[0].emails.count == 4 && matters[0].state == "Cancelled; no new time yet", "a quieter email that updates an open item still joins it")
        check(matters[0].emails.map(\.mailID) == ["m-reminder", "m-cancel-invite", "m-cancel-notice", "m-cancel-plain"], "emails stay in received order with their own evidence")
        check(matters[0].emails[1].calendarUID == "uid-interview@example.invalid" && matters[0].emails[2].evidence.hasPrefix("sender-subject:"), "each email keeps the exact evidence that linked it")
        let quiet = try mail("m-quiet", sender: "News <news@example.invalid>", subject: "Weekly digest", minutes: 130)
        let (afterQuiet, quietPlacement) = ReviewMatterLinking.place(matters, message: quiet, headers: .empty, registration: owner, assessment: ReviewMatterAssessment(eligible: false, line: ""), plan: .init(), decision: nil, now: base, newID: nextID)
        check(quietPlacement == .skipped && afterQuiet.count == 1, "an email that would not be a card and links nowhere opens no item")
        let (reassessed, again) = ReviewMatterLinking.place(matters, message: cancelledNotice, headers: .empty, registration: owner, assessment: eligible, plan: ReviewMatterLinking.plan(message: cancelledNotice, headers: .empty, registration: owner, matters: matters, dismissedMailIDs: [], now: base),
                                                             decision: .init(choice: .new, title: nil, state: nil), now: base, newID: nextID)
        check(again == .refreshed("matter-1") && reassessed.count == 1 && reassessed[0].emails.count == 4, "a reassessment never moves an email out of its item")
        let other = ReviewMatter(id: "matter-other", registration: owner, title: "Other", state: "", emails: [], created: base)
        let hijackPlan = ReviewMatterLinkPlan(deterministic: .init(matterID: "matter-1", kind: .thread, evidence: "thread:x"), aliases: ["item_0": "matter-1", "item_1": "matter-other"])
        let (_, hijack) = ReviewMatterLinking.place(matters + [other], message: try mail("m-thread", subject: "Re: x", minutes: 200), headers: .empty, registration: owner, assessment: eligible, plan: hijackPlan, decision: .init(choice: .update(matterID: "matter-other"), title: nil, state: nil), now: base, newID: nextID)
        check(hijack == .linked("matter-1", .thread), "exact thread evidence wins over the assessment choosing another item")

        // MARK: Split and put back
        var split: [ReviewMatter], splitID: String
        (split, splitID) = try ReviewMatterLinking.split(matters, matterID: "matter-1", mailID: "m-cancel-notice", registration: owner, now: base, newID: nextID)
        let origin = split.first { $0.id == "matter-1" }!, separated = split.first { $0.id == splitID }!
        check(origin.emails.count == 3 && origin.refuses("m-cancel-notice") && separated.emails.map(\.mailID) == ["m-cancel-notice"] && separated.splitFrom == "matter-1" && separated.emails[0].link == .split, "split moves one email into its own item and remembers where it came from")
        let resplitPlan = ReviewMatterLinking.plan(message: cancelledNotice, headers: .empty, registration: owner, matters: split, dismissedMailIDs: [], now: base)
        check(resplitPlan.deterministic?.matterID == splitID && !resplitPlan.aliases.values.contains("matter-1"), "a split email is never offered its old item again")
        let (stillSplit, _) = ReviewMatterLinking.place(split, message: cancelledNotice, headers: .empty, registration: owner, assessment: eligible, plan: ReviewMatterLinkPlan(aliases: ["item_0": "matter-1"]), decision: .init(choice: .update(matterID: "matter-1"), title: nil, state: nil), now: base, newID: nextID)
        check(stillSplit.first { $0.id == "matter-1" }!.emails.count == 3, "even a stale assessment naming the old item cannot pull a split email back")
        do { _ = try ReviewMatterLinking.split(split, matterID: splitID, mailID: "m-cancel-notice", registration: owner, now: base); check(false, "an item with one email cannot be split") } catch { check(error as? ReviewMatterFailure == .lastEmail, "splitting the last email is refused") }
        do { _ = try ReviewMatterLinking.split(split, matterID: "matter-1", mailID: "m-missing", registration: owner, now: base); check(false, "unknown emails cannot be split") } catch { check(error as? ReviewMatterFailure == .unknownEmail, "splitting an unknown email is refused") }
        do { _ = try ReviewMatterLinking.split(split, matterID: "matter-1", mailID: "m-reminder", registration: "other-registration", now: base); check(false, "other registrations cannot split") } catch { check(error as? ReviewMatterFailure == .unknownItem, "another registration's item is refused") }
        let (putBack, returned) = try ReviewMatterLinking.putBack(split, matterID: splitID, registration: owner, now: base)
        check(returned == "matter-1" && putBack.count == 1 && putBack[0].emails.count == 4 && putBack[0].splitOut == nil && putBack[0].emails.contains { $0.link == .putBack }, "put back returns the email and forgets the split")
        do { _ = try ReviewMatterLinking.putBack(putBack, matterID: "matter-1", registration: owner, now: base); check(false, "an unsplit item cannot be put back") } catch { check(error as? ReviewMatterFailure == .notSplit, "put back needs a split item") }

        // MARK: Display grouping, dismiss and reopen
        func card(_ id: String, minutes: Double, rank: Int = 1) -> ReviewItemCardInput { .init(mailID: id, received: base.addingTimeInterval(minutes * 60), rank: rank) }
        let lone = card("m-lone", minutes: 90, rank: 0)
        var groups = ReviewItemGrouping.groups(cards: [card("m-reminder", minutes: 0), card("m-cancel-invite", minutes: 120), card("m-cancel-notice", minutes: 121), lone], matters: matters, registration: owner)
        check(groups.count == 2 && groups[0].id == "m-lone" && groups[0].matterID == nil, "an email outside any item stays a single card; rank still orders the inbox")
        let interview = groups[1]
        check(interview.id == "matter-1" && interview.cardMailIDs == ["m-cancel-notice", "m-cancel-invite", "m-reminder"] && interview.memberMailIDs.count == 4, "four related emails show as one item, newest first, with every email listed")
        check(interview.title == "Interview with Northwind, Fri 13 Nov" && interview.state == "Cancelled; no new time yet" && interview.updated && interview.emailCount == 4, "the item shows its matter title, latest state, Updated and the email count")
        groups = ReviewItemGrouping.groups(cards: [card("m-lone", minutes: 90), card("m-cancel-plain", minutes: 122)], matters: matters, registration: owner)
        check(groups.first?.id == "matter-1", "with equal rank the most recently updated item moves to the top")
        check(ReviewItemGrouping.groups(cards: [lone], matters: matters, registration: owner).map(\.id) == ["m-lone"], "a dismissed item (no current card) is not shown")
        let reopenedMessage = try mail("m-new-time", subject: "A new time for your interview", minutes: 2000)
        let reopenPlan = ReviewMatterLinking.plan(message: reopenedMessage, headers: .empty, registration: owner, matters: matters, dismissedMailIDs: Set(matters[0].emails.map(\.mailID)), now: base.addingTimeInterval(2000 * 60))
        check(reopenPlan.rows.first?["status"] == "dismissed", "the dismissed item is offered as dismissed")
        let (reopened, reopenPlacement) = ReviewMatterLinking.place(matters, message: reopenedMessage, headers: .empty, registration: owner, assessment: eligible, plan: reopenPlan, decision: .init(choice: .update(matterID: "matter-1"), title: nil, state: "New time offered: Tue 17 Nov 14:00"), now: base.addingTimeInterval(2000 * 60), newID: nextID)
        groups = ReviewItemGrouping.groups(cards: [card("m-new-time", minutes: 2000)], matters: reopened, registration: owner)
        check(reopenPlacement == .linked("matter-1", .ai) && groups.count == 1 && groups[0].id == "matter-1" && groups[0].memberMailIDs.count == 5 && groups[0].state == "New time offered: Tue 17 Nov 14:00", "a genuinely new email reopens the dismissed item with its whole history")
        var seen = reopened; seen[0].seenAt = base.addingTimeInterval(3000 * 60)
        check(!ReviewItemGrouping.groups(cards: [card("m-new-time", minutes: 2000)], matters: seen, registration: owner)[0].updated, "Updated clears once the human has looked")
        check(ReviewItemGrouping.groups(cards: [card("m-reminder", minutes: 0)], matters: matters, registration: "other-registration")[0].matterID == nil, "another registration's items never group this registration's cards")
        let single = ReviewItemGrouping.groups(cards: [card("m-ship-1", minutes: 0)], matters: shipMatters, registration: owner)[0]
        check(single.id == "m-ship-1" && single.title == nil && single.state == nil && !single.updated, "a one-email item looks exactly like today's card")

        // MARK: One-time conversion against disposable storage
        let container = try ModelContainer(for: CachedDashboard.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        var store = ReviewMatterStore(container: container)
        check(store.readable && store.state.matters.isEmpty, "a fresh store starts empty and readable")
        let open = [(first, "Interview on Friday at 10:00."), (try mail("m-conv-cancel", subject: "Cancelled: Interview with Northwind on Friday", minutes: 30), "Cancelled."), (shipped1, "Shipped."), (shipped2, "Shipped again.")]
        try store.convertIfNeeded(registration: owner, emails: open, now: base)
        check(store.state.converted[owner] == base && store.state.matters.count == 3, "conversion groups by sender + subject and gives every other open email its own item")
        check(store.state.matters.first { $0.contains("m-reminder") }!.emails.map(\.mailID) == ["m-reminder", "m-conv-cancel"] && store.state.matters.allSatisfy { $0.emails.allSatisfy { $0.link == .converted } }, "converted links are labelled as such")
        let repository = LocalRecordRepository(container: container)
        let stored = try repository.read(ReviewMatterStore.key)
        check(stored != nil && (try? repository.read(ReviewMatterStore.recoveryKey)) == nil, "the record is written and read back; nothing to keep for recovery the first time")
        try store.convertIfNeeded(registration: owner, emails: open + [(try mail("m-later", subject: "Other", minutes: 40), "Other")], now: base.addingTimeInterval(60))
        check(try repository.read(ReviewMatterStore.key) == stored, "conversion runs once per registration")
        store = ReviewMatterStore(container: container)
        check(store.readable && store.state.matters.count == 3 && store.state.converted[owner] == base, "a reopened store reads the same items")
        try store.convertIfNeeded(registration: "second-registration", emails: [(try mail("m-second", subject: "Second account email", minutes: 0, account: "second"), "Second")], now: base)
        check(try repository.read(ReviewMatterStore.recoveryKey) == stored && store.state.matters.count == 4, "a later conversion keeps the previous record for recovery in the same transaction")
        let placed = store.place(message: cancelledNotice, headers: .empty, registration: owner, assessment: eligible, plan: store.plan(message: cancelledNotice, headers: .empty, registration: owner, dismissedMailIDs: []), response: nil, now: base)
        check(placed == .linked(store.state.matters.first { $0.contains("m-reminder") }!.id, .senderSubject), "the store places an assessed email with the shared rules")
        let interviewID = store.state.matters.first { $0.contains("m-reminder") }!.id
        let separatedID = try store.split(matterID: interviewID, mailID: "m-cancel-notice", registration: owner)
        store = ReviewMatterStore(container: container)
        check(store.matter(interviewID)?.refuses("m-cancel-notice") == true && store.matter(separatedID)?.splitFrom == interviewID, "a split survives reopening")
        try store.putBack(matterID: separatedID, registration: owner)
        check(store.matter(interviewID)?.emails.count == 3 && store.matter(separatedID) == nil, "put back is saved")
        store.markSeen(interviewID, now: base.addingTimeInterval(9999))
        check(store.matter(interviewID)?.showsUpdate == false, "seeing an updated item is saved")

        // An unreadable record is preserved byte for byte and grouping is switched off, not overwritten.
        let unreadable = Data(#"{"version":2,"matters":[],"converted":{}}"#.utf8)
        try repository.write([ReviewMatterStore.key: unreadable])
        store = ReviewMatterStore(container: container)
        check(!store.readable && store.error != nil && store.matters(owner).isEmpty, "a newer or broken record is not read")
        check(store.place(message: first, headers: .empty, registration: owner, assessment: eligible, plan: .init(), response: nil) == .skipped && (try? store.split(matterID: interviewID, mailID: "m-reminder", registration: owner)) == nil, "an unreadable store refuses every change")
        try store.convertIfNeeded(registration: "third-registration", emails: open, now: base)
        check(try repository.read(ReviewMatterStore.key) == unreadable, "the unreadable original is left untouched")

        print("ReviewMatterChecks passed \(checks) checks")
    }
}
