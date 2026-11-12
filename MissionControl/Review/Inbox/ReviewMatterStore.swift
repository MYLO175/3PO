import Foundation
import Observation
import SwiftData

/// Saved Review items (record `reviewMatters`). Email assessments stay in `emailSummaries`
/// unchanged; this record only says which emails belong to the same matter and why.
/// No AI and no source reads happen here.
@MainActor @Observable final class ReviewMatterStore {
    static let key = "reviewMatters"
    /// The record as it was before the one-time grouping, kept for recovery.
    static let recoveryKey = "reviewMatters.recovery.before-conversion"
    private(set) var state = ReviewMatterState()
    private(set) var readable = true
    var error: String?
    @ObservationIgnored private let container: ModelContainer?

    init(container: ModelContainer?) {
        self.container = container
        do {
            if let data = try LocalRecordRepository.read(Self.key, container: container) {
                let saved = try JSONDecoder().decode(ReviewMatterState.self, from: data)
                guard saved.version == 1 else { throw ReviewMatterFailure.unreadable }
                state = saved
            }
        } catch { readable = false; self.error = ReviewMatterFailure.unreadable.localizedDescription }
    }

    func matters(_ registration: String) -> [ReviewMatter] { readable ? state.matters.filter { $0.registration == registration } : [] }
    func matter(_ id: String) -> ReviewMatter? { state.matters.first { $0.id == id } }

    func plan(message: MailMessage, headers: MailThreadHeaders, registration: String, dismissedMailIDs: Set<String>, now: Date = .now) -> ReviewMatterLinkPlan {
        guard readable else { return .init() }
        return ReviewMatterLinking.plan(message: message, headers: headers, registration: registration, matters: state.matters, dismissedMailIDs: dismissedMailIDs, now: now)
    }

    /// Places one assessed email. Never throws: a failed save leaves the item list as it was and
    /// the email shows on its own, so grouping can never fail an assessment.
    @discardableResult func place(message: MailMessage, headers: MailThreadHeaders, registration: String, assessment: ReviewMatterAssessment, plan: ReviewMatterLinkPlan, response: String?, now: Date = .now) -> ReviewMatterPlacement {
        guard readable else { return .skipped }
        let decision = response.flatMap { ReviewMatterLinking.decision($0, plan: plan) }
        let (matters, placement) = ReviewMatterLinking.place(state.matters, message: message, headers: headers, registration: registration, assessment: assessment, plan: plan, decision: decision, now: now)
        guard placement != .skipped else { return .skipped }
        var next = state; next.matters = ReviewMatterLinking.pruned(matters, now: now)
        do { try commit(next); error = nil } catch { self.error = "Review item could not be saved: " + error.localizedDescription; return .skipped }
        return placement
    }

    @discardableResult func split(matterID: String, mailID: String, registration: String, now: Date = .now) throws -> String {
        guard readable else { throw ReviewMatterFailure.unreadable }
        let (matters, id) = try ReviewMatterLinking.split(state.matters, matterID: matterID, mailID: mailID, registration: registration, now: now)
        var next = state; next.matters = matters
        try commit(next)
        return id
    }

    @discardableResult func putBack(matterID: String, registration: String, now: Date = .now) throws -> String {
        guard readable else { throw ReviewMatterFailure.unreadable }
        let (matters, id) = try ReviewMatterLinking.putBack(state.matters, matterID: matterID, registration: registration, now: now)
        var next = state; next.matters = matters
        try commit(next)
        return id
    }

    /// The human looked at an updated item (expanded it, opened Explore or an email).
    func markSeen(_ matterID: String?, now: Date = .now) {
        guard readable, let matterID, let index = state.matters.firstIndex(where: { $0.id == matterID }), state.matters[index].showsUpdate else { return }
        var next = state; next.matters[index].seenAt = now
        do { try commit(next) } catch { self.error = "Review item could not be saved: " + error.localizedDescription }
    }

    /// Once per registration: group the emails already open in Review (sender + subject rule only)
    /// and give each the item the next assessment can link to. The previous record, if any, is kept
    /// under `recoveryKey` in the same transaction, and the result is read back before it is used.
    func convertIfNeeded(registration: String, emails: [(MailMessage, String)], now: Date = .now) throws {
        guard readable, state.converted[registration] == nil else { return }
        guard let container else { throw ReviewMatterFailure.readback }
        let repository = LocalRecordRepository(container: container)
        let previous = try repository.read(Self.key)
        var next = state
        next.matters = ReviewMatterLinking.convert(registration: registration, emails: emails, existing: state.matters, now: now)
        next.converted[registration] = now
        try commit(next, recovery: previous)
    }

    private func commit(_ next: ReviewMatterState, recovery: Data? = nil) throws {
        guard let container else { throw ReviewMatterFailure.readback }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(next)
        var values = [Self.key: data]
        if let recovery { values[Self.recoveryKey] = recovery }
        let repository = LocalRecordRepository(container: container)
        try repository.write(values)
        guard try repository.read(Self.key) == data, (try? JSONDecoder().decode(ReviewMatterState.self, from: data)) != nil else { throw ReviewMatterFailure.readback }
        state = next
    }

    #if DEBUG
    func seedPreviewFixture(_ matters: [ReviewMatter], registration: String) throws {
        guard ["--preview-review-inbox", "--validate-review-inbox"].contains(where: ProcessInfo.processInfo.arguments.contains) else { throw ReviewMatterFailure.unreadable }
        var next = state; next.matters = matters; next.converted[registration] = .now
        try commit(next)
    }
    #endif
}
