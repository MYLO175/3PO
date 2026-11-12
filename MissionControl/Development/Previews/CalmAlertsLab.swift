#if DEBUG
import Foundation

/// `--lab-calm-alerts` with the heartbeat lab (12 November): fictional Activity outcomes that show
/// which alerts stay. In memory only; no sources, AI or saves.
/// - a partly completed heartbeat: quiet, never on the pill or in the list;
/// - the same heartbeat failure three times in a row: an alert that clears when the lab's next
///   simulated heartbeat finishes;
/// - a save that needs checking: a real alert that stays until dismissed;
/// - a request stopped by the old supplied-memory check: quiet, shown as a plain stop in the list.
@MainActor enum CalmAlertsLab {
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("--lab-calm-alerts") }
    static func seed(_ model: DashboardModel) {
        guard enabled, !model.aiActivity.state.records.contains(where: { $0.id == "lab-uncertain-save" }) else { return }
        let registration = model.inference.activeID, now = Date.now
        func run(_ id: String, minutes: Double, brief: Bool, failed: [String], done: [String], failure: String?) -> PAReviewRun {
            var steps = PAHeartbeatRules.stages()
            for index in steps.indices { steps[index].status = failed.contains(steps[index].id) ? "failed" : done.contains(steps[index].id) ? "done" : "pending" }
            let started = now.addingTimeInterval(-minutes * 60)
            return PAReviewRun(id: id, started: started, finished: started.addingTimeInterval(40), manual: false, phase: failure == nil ? "idle" : "failed",
                               detail: "Fictional heartbeat", checkedAccounts: 2, waitingAccounts: brief ? 0 : 1, briefUpdated: brief, steps: steps, failure: failure, mailCollectionIndependent: true)
        }
        let provider = "Claude couldn't complete this request. Nothing further was run."
        let runs = [
            run("lab-partial", minutes: 50, brief: true, failed: ["learning"], done: ["sources", "feedback", "email", "suggestions", "brief"], failure: "Memory: Fictional learning reply was cut off."),
            run("lab-failed-1", minutes: 40, brief: false, failed: ["email"], done: ["sources", "feedback", "learning"], failure: provider),
            run("lab-failed-2", minutes: 30, brief: false, failed: ["email"], done: ["sources", "feedback", "learning"], failure: provider),
            run("lab-failed-3", minutes: 20, brief: false, failed: ["email"], done: ["sources", "feedback", "learning"], failure: provider)
        ]
        for value in runs { record(model, registration: registration, run: value) }
        let conversation = model.assistant.openPA() ?? UUID()
        _ = model.aiActivity.upsert(.init(id: "lab-uncertain-save", registration: registration, kind: .action, state: .uncertain, title: "3PO actions",
            message: "A save needs checking. The fictional dentist appointment may not have been added; check Calendar before asking again.",
            created: now.addingTimeInterval(-70 * 60), finished: now.addingTimeInterval(-69 * 60), destination: .assistant(targetID: conversation.uuidString)))
        _ = model.aiActivity.upsert(.init(id: "lab-legacy-stop", registration: registration, kind: .action, state: .partial, title: "3PO actions",
            message: "The request stopped because a supplied memory was forgotten or its source access was withdrawn. Check any saved receipt before repeating.",
            created: now.addingTimeInterval(-15 * 60), finished: now.addingTimeInterval(-15 * 60 + 20), destination: .assistant(targetID: conversation.uuidString)))
    }
    /// The lab's simulated heartbeat finished: it completes every stage, which clears the repeated failure.
    static func finished(_ model: DashboardModel, runID: String) {
        guard enabled else { return }
        var steps = PAHeartbeatRules.stages()
        for index in steps.indices { steps[index].status = "done" }
        let now = Date.now
        record(model, registration: model.inference.activeID, run: PAReviewRun(id: "lab-" + runID, started: now.addingTimeInterval(-12), finished: now, manual: false, phase: "idle",
            detail: "Fictional heartbeat", checkedAccounts: 2, briefUpdated: true, steps: steps, mailCollectionIndependent: true))
    }
    private static func record(_ model: DashboardModel, registration: String, run: PAReviewRun) {
        model.heartbeat.previewRecord(registration, run: run)
        let state: AIActivityStatus = run.failure == nil ? .succeeded : run.briefUpdated == true ? .partial : .failed
        _ = model.aiActivity.upsert(.init(id: "heartbeat:" + run.id, registration: registration, kind: .heartbeat, state: state, title: "Heartbeat",
            message: [run.summary, run.failure].compactMap { $0 }.joined(separator: " · "), created: run.started, finished: run.finished, destination: .heartbeat(targetID: run.id)))
    }
}
#endif
