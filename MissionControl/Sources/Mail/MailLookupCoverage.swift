import Foundation

enum MailLookupCoverage {
    static func folderKey(_ window: MailWindowProgress) -> String {
        // Structured identity avoids collisions from mailbox names containing separators.
        let parts = [window.accountID,window.mailboxRole?.rawValue ?? "inbox",window.mailboxName ?? ""]
        return String(decoding:(try? JSONEncoder().encode(parts)) ?? Data(),as:UTF8.self)
    }
    static func next(_ windows: [MailWindowProgress], failedFolders: Set<String>) -> Int? {
        windows.firstIndex { !$0.complete && !failedFolders.contains(folderKey($0)) }
    }
    static func hasMore(_ windows: [MailWindowProgress], failedFolders: Set<String>, results: [MailMessage], delivered: Set<String>) -> Bool {
        next(windows,failedFolders:failedFolders) != nil || results.contains { !delivered.contains($0.id) }
    }
    static func status(_ windows: [MailWindowProgress], failedFolders: Set<String>, matched: Int, failedBodies: Int, hasMore: Bool) -> String {
        let complete = windows.filter(\.complete).count
        let unavailable = windows.filter { !$0.complete && failedFolders.contains(folderKey($0)) }.count
        let warning = unavailable > 0 || failedBodies > 0
        return "\(complete)/\(windows.count) account/mailbox/date windows searched · \(matched) header keyword matches. " + (hasMore ? "Partial; Continue mail search reads another bounded batch. " : warning ? "Available reads finished; requested coverage remains partial. " : "Requested header search complete. ") + (unavailable > 0 ? "\(unavailable) windows unavailable. " : "") + (failedBodies > 0 ? "\(failedBodies) matched previews unavailable; only headers were supplied. " : "") + (warning ? "Retry unavailable mail reads only when ready." : "")
    }
}

/// Time limits for a mail search an external assistant is waiting on (13 December). Its adapter stops
/// waiting at `replyBy`; a timed-out search used to be reported as "3PO is unavailable" and its found
/// messages were then counted as delivered, so continue_mail skipped them.
enum MailLookupBudget {
    /// Stop starting new Mail reads this long before the caller stops waiting; one read rarely takes longer.
    static let newReads: TimeInterval = 13
    /// An answer finished this close to the caller's limit, or after it, may never arrive: deliver it again.
    static let delivery: TimeInterval = 1.5
    static func readDeadline(replyBy: Date?) -> Date? { replyBy?.addingTimeInterval(-newReads) }
    static func mayBeUndelivered(replyBy: Date?, now: Date = .now) -> Bool {
        replyBy.map { now >= $0.addingTimeInterval(-delivery) } ?? false
    }
    /// Another Mail read may start: always the call's first one (each call makes progress), then only before the deadline.
    static func mayStart(readsSoFar: Int, deadline: Date?, now: Date = .now) -> Bool {
        readsSoFar == 0 || deadline.map { now < $0 } ?? true
    }
}
