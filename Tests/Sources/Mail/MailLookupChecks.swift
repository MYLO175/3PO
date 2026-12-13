import Foundation
@main struct Checks {
    static func main() async throws {
        try listingChecks()
        try await deadlineChecks()
        try lookupChecks()
    }
    static func mail(_ id: String, account: String = "A", received: Date, role: String? = nil, replied: Bool = false) throws -> MailMessage {
        var object: [String: Any] = ["id": id, "accountID": account, "account": "Fictional " + account, "messageID": Int(id.split(separator: ":").last!)!, "internetMessageID": id + "@example.invalid", "sender": "Sender <s@example.invalid>", "subject": "Subject " + id, "received": received.ISO8601Format(), "unread": false, "replied": replied, "flagged": false]
        if let role { object["mailboxRole"] = role }
        return try JSONDecoder().decode(MailMessage.self, from: JSONSerialization.data(withJSONObject: object))
    }
    /// list_mail (13 December): window rules, exclusions, newest-first capture, paging, items and coverage.
    static func listingChecks() throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let now = try ActionRules.date("2026-12-13", dateOnly: true, calendar: calendar).addingTimeInterval(15 * 3600)
        func day(_ value: String, hour: Double = 9) throws -> Date { try ActionRules.date(value, dateOnly: true, calendar: calendar).addingTimeInterval(hour * 3600) }
        var messages = [try mail("A:1", received: day("2026-12-12")), try mail("A:2", received: day("2026-12-13", hour: 8)), try mail("B:3", account: "B", received: day("2026-12-12", hour: 10)),
                        try mail("A:4", received: day("2026-12-12", hour: 11), role: "sent"), try mail("A:5", received: day("2026-12-10")), try mail("A:6", received: day("2026-11-01"))]
        let listing = try MailListing(start: "2026-12-12", end: nil, messages: messages, excluded: ["B"], now: now, calendar: calendar)
        precondition(listing.messages.map(\.id) == ["A:2", "A:1"], "Newest first; excluded accounts, other folders and mail outside the window are left out")
        precondition(listing.continues(start: "2026-12-12", end: nil, offset: 0, excluded: ["B"]))
        precondition(!listing.continues(start: "2026-12-12", end: "2026-12-14", offset: 0, excluded: ["B"]), "Later pages need the same arguments")
        precondition(!listing.continues(start: "2026-12-12", end: nil, offset: 0, excluded: []), "A changed exclusion restarts the listing")
        precondition(!listing.continues(start: "2026-12-12", end: nil, offset: 2, excluded: ["B"]) && !listing.continues(start: "2026-12-12", end: nil, offset: -1, excluded: ["B"]))
        let item = MailListing.item(listing.messages[0], recipients: nil), received = DateRules.localTimestamp(try day("2026-12-13", hour: 8))
        precondition(item["to"] is NSNull && item["cc"] is NSNull && item["received"] as? String == received && item["replied"] as? Bool == false)
        let known = MailListing.item(listing.messages[0], recipients: .init(to: ["Me <me@example.invalid>"], cc: []))
        precondition(known["to"] as? [String] == ["Me <me@example.invalid>"] && known["cc"] as? [String] == [])
        for (start, end) in [("2026-12-12", "2026-12-12"), ("2026-11-01", "2026-12-13"), ("2026-10-01", "2026-11-01"), ("12/12/2026", nil)] as [(String, String?)] {
            var failed = false
            do { _ = try MailListing(start: start, end: end, messages: messages, excluded: [], now: now, calendar: calendar) } catch { failed = true }
            precondition(failed, "Refused: \(start) to \(end ?? "now")")
        }
        let clamped = try MailListing(start: "2026-11-12", end: "2026-12-13", messages: messages, excluded: [], now: now, calendar: calendar)
        precondition(clamped.start > clamped.requestedStart && !clamped.messages.contains { $0.id == "A:6" })
        precondition(clamped.coverage(index: MailIndexState(), accounts: [], calendar: calendar)["startMovedToCollectionHorizon"] as? Bool == true)
        messages = try (1...120).map { try mail("A:\($0)", received: now.addingTimeInterval(-Double($0) * 600)) }
        let long = try MailListing(start: "2026-12-12", end: nil, messages: messages, excluded: [], now: now, calendar: calendar)
        let first = long.page(0), second = long.page(50), third = long.page(100)
        precondition(first.messages.count == 50 && first.nextOffset == 50 && second.nextOffset == 100 && third.messages.count == 20 && third.nextOffset == nil)
        precondition(Set((first.messages + second.messages + third.messages).map(\.id)).count == 120, "Pages neither repeat nor skip")
        precondition(long.page(500).messages.isEmpty)
        var index = MailIndexState()
        index.prepare(accounts: [.init(id: "A", title: "Fictional A"), .init(id: "B", title: "Fictional B")], now: now, calendar: calendar)
        for i in index.windows.indices where index.windows[i].accountID == "A" { index.windows[i].lastSuccess = now }
        index.monitors?[0].lastSuccess = now
        index.failed("B", detail: "Fictional timeout", now: now)
        let coverage = long.coverage(index: index, accounts: [.init(id: "A", title: "Fictional A"), .init(id: "B", title: "Fictional B")], calendar: calendar)
        let accounts = coverage["accounts"] as! [[String: Any]]
        precondition(accounts.count == 2 && accounts[0]["daysCollected"] as? Int == 2 && accounts[0]["daysInWindow"] as? Int == 2 && accounts[0]["lastArrivalCheck"] is String)
        precondition(accounts[1]["daysCollected"] as? Int == 0 && accounts[1]["issue"] as? String == "Fictional timeout" && accounts[1]["lastArrivalCheck"] is NSNull)
        precondition((coverage["note"] as! String).contains("not proof"), "Coverage never claims a complete inbox")
        // Budget for a caller that stops waiting (search_mail / continue_mail over MCP).
        let replyBy = now.addingTimeInterval(25)
        precondition(MailLookupBudget.readDeadline(replyBy: replyBy) == now.addingTimeInterval(12) && MailLookupBudget.readDeadline(replyBy: nil) == nil)
        precondition(MailLookupBudget.mayStart(readsSoFar: 0, deadline: now.addingTimeInterval(-60), now: now), "Each call makes progress")
        precondition(!MailLookupBudget.mayStart(readsSoFar: 1, deadline: now, now: now) && MailLookupBudget.mayStart(readsSoFar: 5, deadline: nil, now: now))
        precondition(!MailLookupBudget.mayBeUndelivered(replyBy: replyBy, now: now) && MailLookupBudget.mayBeUndelivered(replyBy: replyBy, now: replyBy.addingTimeInterval(-1)) && !MailLookupBudget.mayBeUndelivered(replyBy: nil, now: now))
        let cc = try JSONDecoder().decode(MailMessage.self, from: Data(#"{"id":"A:9","accountID":"A","account":"A","messageID":9,"internetMessageID":"x@example.invalid","sender":"S","subject":"T","received":"2026-12-12T09:00:00Z","unread":false,"replied":true,"flagged":false,"recipients":["Me <me@example.invalid>"],"ccRecipients":["Team <team@example.invalid>"]}"#.utf8))
        precondition(cc.ccRecipients == ["Team <team@example.invalid>"])
        let restored = try JSONDecoder().decode(MailMessage.self, from: JSONEncoder().encode(cc))
        precondition(restored.ccRecipients == cc.ccRecipients && restored.recipients == cc.recipients)
        let recipients = try JSONDecoder().decode(MailRecipients.self, from: Data(#"{"messages":[],"accounts":[],"errors":["Mail: fictional"]}"#.utf8))
        precondition(recipients.recipients == nil && recipients.errors.count == 1, "A helper failure decodes as an error, not as empty recipients")
        print("PASS: list_mail window, exclusions, captured pages, items, coverage; mail time budget; Cc decoding")
    }
    static func deadlineChecks() async throws {
        let quick = try await MailReadDeadline.run(until: .now.addingTimeInterval(2)) { 7 }
        precondition(quick == 7)
        let started = Date.now
        do {
            _ = try await MailReadDeadline.run(until: .now.addingTimeInterval(0.2)) { () async throws -> Int in try await Task.sleep(for: .seconds(5)); return 1 }
            preconditionFailure("A slow read must not be waited for")
        } catch is MailReadDeadline.Expired {}
        precondition(Date.now.timeIntervalSince(started) < 1.5, "The caller stops waiting at the deadline")
        do { _ = try await MailReadDeadline.run(until: .now.addingTimeInterval(2)) { () async throws -> Int in throw MailServiceError.timedOut }; preconditionFailure("Errors pass through") }
        catch MailServiceError.timedOut {}
        print("PASS: Mail read deadline")
    }
    static func lookupChecks() throws {
        assert(MailLookupRules.requested("Find Alice's email from September"))
        assert(MailLookupRules.requested("What did the old email about the course say?"))
        assert(MailLookupRules.requested("Continue the email search."))
        let answerRequest = MailLookupRules.answerRequest(original:"What did Alice's September course email say?")
        assert(answerRequest.contains("What did Alice's September course email say?"))
        assert(answerRequest.contains("app has already performed"))
        assert(!MailLookupRules.requested("What is going on today?"))
        assert(MailLookupRules.roles("Find Alice's emails") == [.inbox,.sent,.archive])
        assert(MailLookupRules.roles("Search sent emails for Alice") == [.sent])
        assert(MailLookupRules.roles("Find emails Alice sent me last week") == [.inbox,.sent,.archive])
        assert(MailLookupRules.roles("Find what I sent Alice last week") == [.sent])
        assert(MailLookupRules.requested("Find what I sent Alice last week"))
        assert(MailLookupRules.roles("Find archived emails from Alice") == [.archive])
        assert(MailLookupRules.roles("Search inbox and sent mail for Alice") == [.inbox,.sent])
        let plan = MailLookupPlan(message:"",terms:["Alice","Course"],start:"2026-09-01",end:"2026-10-01")
        let terms = try MailLookupRules.terms(plan,request:"Find Alice's Course email from September")
        assert(terms == ["Alice","Course"])
        let expanded = try MailLookupRules.terms(MailLookupPlan(message:"",terms:["COMET","module selection"],start:nil,end:nil),request:"when do I submit engineering modules on commet?")
        assert(expanded == ["COMET","module selection"], "Read-only typo corrections and topic synonyms must not demand exact subjects")
        assert(MailLookupRules.retryRequested("try again") && MailLookupRules.retryRequested("check again please"))
        assert(!MailLookupRules.retryRequested("what happened?"))
        let raw = #"{"id":"test:1","accountID":"test","account":"Test","messageID":1,"internetMessageID":"fake@example.invalid","sender":"ALICE@example.invalid","subject":"Private invitation","received":"2026-09-15T12:00:00Z","unread":true,"replied":false,"flagged":false}"#
        let message = try JSONDecoder().decode(MailMessage.self,from:Data(raw.utf8))
        assert(message.mailboxName == nil)
        let archived = try JSONDecoder().decode(MailMessage.self,from:Data(raw.replacingOccurrences(of:"\"flagged\":false",with:"\"flagged\":false,\"mailboxName\":\"Archive\"").utf8))
        assert(archived.mailboxName == "Archive")
        let restored = try JSONDecoder().decode(MailMessage.self,from:JSONEncoder().encode(archived))
        assert(restored.id == message.id && restored.mailboxName == "Archive")
        let sent = try JSONDecoder().decode(MailMessage.self,from:Data(raw.replacingOccurrences(of:"ALICE@example.invalid",with:"Me@example.invalid").replacingOccurrences(of:"\"flagged\":false",with:"\"flagged\":false,\"mailboxRole\":\"sent\",\"recipients\":[\"Alice <alice@example.invalid>\"]").utf8))
        assert(MailLookupRules.matches(sent,terms:["Alice"]))
        assert(!MailLookupRules.matches(sent,terms:["Bob"]))
        assert(MailLookupRules.matches(message,terms:terms))
        assert(!MailLookupRules.matches(message,terms:["Unrelated"]))
        for bad in [MailLookupPlan(message:"",terms:["email"],start:nil,end:nil),MailLookupPlan(message:"",terms:[],start:nil,end:nil)] {
            var failed = false
            do { _ = try MailLookupRules.terms(bad,request:"Find Alice's email") } catch { failed = true }
            assert(failed)
        }
        let start = Date(timeIntervalSince1970:1_790_000_000)
        var blocked = MailWindowProgress(id:"failed-one",accountID:"A",start:start,end:start.addingTimeInterval(86400),mailboxName:"Inbox",mailboxRole:.inbox)
        let anotherDay = MailWindowProgress(id:"failed-two",accountID:"A",start:start.addingTimeInterval(-86400),end:start,mailboxName:"Inbox",mailboxRole:.inbox)
        let healthy = MailWindowProgress(id:"healthy",accountID:"B",start:start,end:start.addingTimeInterval(86400),mailboxName:"Inbox",mailboxRole:.inbox)
        let sentWindow = MailWindowProgress(id:"sent",accountID:"A",start:start,end:start.addingTimeInterval(86400),mailboxName:"Sent",mailboxRole:.sent)
        let failedKey = MailLookupCoverage.folderKey(blocked), failed: Set<String> = [failedKey]
        assert(MailLookupCoverage.folderKey(anotherDay) == failedKey)
        assert(MailLookupCoverage.folderKey(sentWindow) != failedKey)
        assert(MailLookupCoverage.next([blocked,anotherDay,healthy],failedFolders:failed) == 2)
        assert(MailLookupCoverage.next([blocked,anotherDay],failedFolders:failed) == nil)
        assert(MailLookupCoverage.next([blocked,anotherDay],failedFolders:[]) == 0, "Explicit retry restores original cursor, not completed coverage")
        blocked.messageIDs = [1,2]; blocked.offset = 1
        assert(MailLookupCoverage.next([blocked],failedFolders:[]) == 0 && blocked.offset == 1 && blocked.messageIDs == [1,2])
        assert(!MailLookupCoverage.hasMore([blocked],failedFolders:failed,results:[],delivered:[]))
        assert(MailLookupCoverage.hasMore([blocked],failedFolders:failed,results:[message],delivered:[]), "A failed AI answer must retain matched evidence for another answer")
        assert(!MailLookupCoverage.hasMore([blocked],failedFolders:failed,results:[message],delivered:[message.id]))
        let partial = MailLookupCoverage.status([blocked,anotherDay],failedFolders:failed,matched:1,failedBodies:1,hasMore:false)
        assert(partial.contains("0/2") && partial.contains("remains partial") && partial.contains("only headers") && !partial.contains("search complete"))
        assert(MailLookupRules.retriesUnavailable("Retry unavailable mail reads."))
        assert(MailLookupRules.continues("Continue the email search.") && MailLookupRules.requested("Retry unavailable mail reads."))
        assert(!MailLookupRules.retriesUnavailable("Retry unavailable mail reads and delete them"))
        print("PASS: mail-specific request routing, meaningful bounded topic expansion, case-insensitive sender/subject matches, generic terms rejected, failed-folder isolation, cursor preservation, incomplete-body coverage and retry intent")
    }
}
