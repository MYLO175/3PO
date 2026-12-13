import Foundation

/// list_mail (13 December, for the Claude app's catch-up and reply skills): received-mail headers in a
/// date window, read from the Inbox headers 3PO has already collected (the background mail check keeps
/// each enabled account's last 30 days in `mailData`). The list itself never queries Apple Mail, so it
/// answers at once; To and Cc for one page come from a bounded Mail read (`MailService.recipients`).
struct MailListing {
    static let pageSize = 50
    static let maximumDays = 31
    static let collectedDays = 30
    /// A listing pages through what it captured at offset 0, so new arrivals or a reconciled day
    /// cannot shift later pages. At most this many headers are captured.
    static let captureLimit = 3000

    /// The arguments as given; later pages must repeat them.
    var request: String
    var start: Date
    var end: Date
    /// The requested start, before it was moved up to the collection horizon.
    var requestedStart: Date
    var excluded: Set<String>
    var messages: [MailMessage]
    var matched: Int

    init(start startText: String, end endText: String?, messages all: [MailMessage], excluded: Set<String>, now: Date = .now, calendar: Calendar = .current) throws {
        let start = try ActionRules.date(startText, dateOnly: true, calendar: calendar)
        let end = try endText.map { try ActionRules.date($0, dateOnly: true, calendar: calendar) }
            ?? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        guard end > start else { throw ActionFailure.message("End must be after start (end is exclusive).") }
        guard end.timeIntervalSince(start) <= Double(Self.maximumDays) * 86400 + 3600 else { throw ActionFailure.message("Choose a window of at most \(Self.maximumDays) days; continue with another window if needed.") }
        let horizon = now.addingTimeInterval(-Double(Self.collectedDays) * 86400)
        guard end > horizon else { throw ActionFailure.message("list_mail covers the Inbox mail 3PO collected in the last \(Self.collectedDays) days. Use search_mail with sender or subject terms for older mail.") }
        let matching = all.filter { message in
            !excluded.contains(message.accountID) && (message.mailboxRole ?? .inbox) == .inbox
                && message.received >= max(start, horizon) && message.received < end
        }.sorted { $0.received != $1.received ? $0.received > $1.received : $0.id < $1.id }
        request = startText + "|" + (endText ?? "")
        self.start = max(start, horizon); self.end = end; requestedStart = start
        self.excluded = excluded
        messages = Array(matching.prefix(Self.captureLimit)); matched = matching.count
    }

    static func request(start: String, end: String?) -> String { start + "|" + (end ?? "") }

    /// Later pages continue only the same listing: same arguments, same excluded accounts, an offset inside it.
    func continues(start: String, end: String?, offset: Int, excluded: Set<String>) -> Bool {
        request == Self.request(start: start, end: end) && self.excluded == excluded && offset >= 0 && offset < max(1, messages.count)
    }

    func page(_ offset: Int) -> (messages: [MailMessage], nextOffset: Int?) {
        guard offset >= 0, offset < messages.count else { return ([], nil) }
        let end = min(messages.count, offset + Self.pageSize)
        return (Array(messages[offset..<end]), end < messages.count ? end : nil)
    }

    /// One listed header. `to`/`cc` are null when Mail did not return them for this message.
    static func item(_ message: MailMessage, recipients: MailRecipients.Lists?) -> [String: Any] {
        ["id": message.id, "sender": message.sender, "subject": message.subject,
         "received": DateRules.localTimestamp(message.received), "account": message.account,
         "to": recipients.map { $0.to as Any } ?? NSNull(), "cc": recipients.map { $0.cc as Any } ?? NSNull(),
         "replied": message.replied, "unread": message.unread, "flagged": message.flagged]
    }

    /// Per enabled account: when its arrivals were last checked, how many of the window's days have
    /// been collected, and any current collection problem. Never claims a complete inbox.
    func coverage(index: MailIndexState, accounts: [MailAccount], calendar: Calendar = .current) -> [String: Any] {
        let enabled = accounts.filter { !excluded.contains($0.id) }
        var days = 0, day = calendar.startOfDay(for: start)
        while day < end { days += 1; day = calendar.date(byAdding: .day, value: 1, to: day)! }
        return [
            "start": DateRules.localTimestamp(start), "end": DateRules.localTimestamp(end),
            "startMovedToCollectionHorizon": requestedStart < start,
            "listed": messages.count, "matched": matched, "excludedAccounts": excluded.count,
            "accounts": enabled.map { account -> [String: Any] in
                let collected = index.windows.filter { $0.accountID == account.id && $0.lastSuccess != nil && $0.end > start && $0.start < end }.count
                let checked = index.monitors?.first(where: { $0.accountID == account.id })?.lastSuccess
                return ["account": account.title,
                        "lastArrivalCheck": checked.map { DateRules.localTimestamp($0) as Any } ?? NSNull(),
                        "daysCollected": min(collected, days), "daysInWindow": days,
                        "issue": index.accountErrors?[account.id].map { String($0.prefix(300)) as Any } ?? NSNull()]
            },
            "note": "These are the Inbox headers 3PO's background mail check has collected. Mail that arrived after an account's last arrival check, days not collected yet, other folders (Sent, Archive, custom) and mail older than \(Self.collectedDays) days are not listed, so a missing email is not proof it was never received. search_mail reads Apple Mail directly by sender or subject; read_email gives a listed message's text."
        ]
    }
}

/// Runs a Mail read but stops waiting at a deadline (13 December, list_mail's To/Cc). The read is
/// cancelled and left to finish on its own: one already running ends its helper promptly, and one
/// queued behind another Mail read never starts. No result is invented for it.
enum MailReadDeadline {
    struct Expired: Error {}
    private final class Gate<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
        @discardableResult func finish(_ result: Result<T, Error>) -> Bool {
            lock.lock(); let waiting = continuation; continuation = nil; lock.unlock()
            guard let waiting else { return false }
            waiting.resume(with: result); return true
        }
    }
    static func run<T: Sendable>(until deadline: Date, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let gate = Gate(continuation)
            let work = Task { () -> Void in
                do { gate.finish(.success(try await operation())) } catch { gate.finish(.failure(error)) }
            }
            Task {
                try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                if gate.finish(.failure(Expired())) { work.cancel() }
            }
        }
    }
}
