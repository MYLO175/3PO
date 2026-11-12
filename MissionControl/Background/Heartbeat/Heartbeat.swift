import Foundation

struct PAHeartbeatAccount: Codable {
    var checked: Date?
    var fingerprint: String?
    var phase = "idle"
    var budgetDay:String? = nil
    var calls:Int? = nil
    var assessed:Date? = nil
    var pending:Bool? = nil
    var mailLanes:[String:PAHeartbeatMailLane]? = nil
    var reviews:[PAReviewRun]? = nil
    var retryAfter:Date? = nil
    var retryReason:String? = nil
    /// Last run at the configured interval (the full review, including learning).
    /// Runs started by new arrivals or a brief time leave it unchanged.
    var fullChecked:Date? = nil
}
struct PAReviewRun:Codable,Identifiable {
    var id:String
    var started:Date
    var finished:Date?
    var manual:Bool
    var phase:String
    var detail:String
    var calls:Int = 0
    var checkedAccounts:Int = 0
    var waitingAccounts:Int = 0
    var preparedItems:Int = 0
    var drafts:Int = 0
    var handled:Int = 0
    var briefUpdated:Bool? = nil
    var questions:Int? = nil
    var steps:[PAHeartbeatStep]? = nil
    var failure:String? = nil
    var mailCollectionIndependent:Bool? = nil

    func outcome(running:Bool = false)->String {
        if finished == nil {return running ? "Running" : "Interrupted"}
        if phase == "suspended" { return "Paused for sleep" }
        if briefUpdated == true || briefNotDue {return ["failed","interrupted"].contains(phase) ? "Partly completed" : "Completed"}
        return phase == "failed" ? "Failed" : phase == "interrupted" ? "Interrupted" : phase == "waiting" ? "Waiting" : "Checked"
    }
    /// The run finished without a brief stage because no set brief time had passed.
    var briefNotDue:Bool {briefUpdated != true && steps?.first{$0.id == "brief"}?.status == "skipped"}
    var summary:String {
        var parts=[briefUpdated == nil ? "Earlier review saved" : briefUpdated == true ? "Brief current" : briefNotDue ? "Brief not due" : "Brief not updated"]
        if preparedItems > 0 {parts.append("\(preparedItems) suggestion\(preparedItems == 1 ? "" : "s")")}
        if drafts > 0 {parts.append("\(drafts) draft\(drafts == 1 ? "" : "s")")}
        if let questions,questions > 0 {parts.append("\(questions) question\(questions == 1 ? "" : "s")")}
        if waitingAccounts > 0 {parts.append(mailCollectionIndependent == true ? "\(waitingAccounts) Mail collection issue\(waitingAccounts == 1 ? "" : "s")" : "\(waitingAccounts) Mail account\(waitingAccounts == 1 ? "" : "s") waiting")}
        return parts.joined(separator:" · ")
    }
}
struct PAHeartbeatStep:Codable,Identifiable {
    var id:String
    var title:String
    var status:String = "pending"
    var detail:String? = nil
    var label:String {
        switch status {case "done":return "Done";case "running":return "Running";case "failed":return "Failed";case "skipped":return "Skipped";case "waiting":return "Waiting";default:return "Not run"}
    }
}
/// Work completed across the captured stages, not an estimate of elapsed time.
/// Finishing a failed/skipped optional stage still advances the review cycle.
struct PAHeartbeatProgress:Equatable {
    var runID:String
    var percentage:Int
    var stage:String
    init(runID:String,steps:[PAHeartbeatStep],finished:Bool = false) {
        self.runID=runID
        let resolved=steps.filter{["done","skipped","waiting","failed"].contains($0.status)}.count
        let fraction=steps.isEmpty ? 0 : Double(resolved)/Double(steps.count)
        percentage=min(finished ? 100 : 99,Int((fraction*100).rounded()))
        stage=finished ? "Heartbeat finished" : steps.first{$0.status == "running"}?.title ?? "Preparing review"
    }
}
struct PAHeartbeatMailLane:Codable {
    var checked:Date?
    var assessed:Date?
    var fingerprint:String?
    var pending=true
    var issue:String?
}
struct PAHeartbeatState: Codable {
    var accounts: [String:PAHeartbeatAccount] = [:]
}
enum PAHeartbeatRules {
    static func currentCompletion(collectedRevision:Int,currentRevision:Int,collectedAt:Date?,now:Date)->Bool {
        collectedRevision >= 0 && collectedRevision == currentRevision && collectedAt.map{now.timeIntervalSince($0) >= 0 && now.timeIntervalSince($0) < 1800} == true
    }
    static func stages()->[PAHeartbeatStep] {
        [.init(id:"sources",title:"Context"),.init(id:"feedback",title:"Your feedback"),.init(id:"email",title:"Email review"),.init(id:"learning",title:"Memory & organisation"),.init(id:"suggestions",title:"Suggestions & drafts"),.init(id:"brief",title:"Today’s brief")]
    }
    // Cache arrivals between completed stages are fresh input to the next stage.
    // Each inference job still validates the exact context it actually supplied.
    static func canContinue(owner:String,currentOwner:String,controls:UUID,currentControls:UUID,scope:String,currentScope:String,day:String,currentDay:String,model:String,currentModel:String)->Bool {
        owner == currentOwner && controls == currentControls && scope == currentScope && day == currentDay && model == currentModel
    }
    static func canPrepareSources(settings:String,currentSettings:String,choices:UUID,currentChoices:UUID,identity:String,currentIdentity:String)->Bool {
        settings == currentSettings && choices == currentChoices && (identity.isEmpty || identity == currentIdentity)
    }
    static let defaultMinutes = 60
    static func nextReview(_ account:PAHeartbeatAccount,now:Date,minutes:Int = defaultMinutes,day:String? = nil,allowance:Int? = nil)->Date {
        if let retry=account.retryAfter {
            if account.retryReason == "failure",let checked=account.checked {return checked.addingTimeInterval(Double(minutes)*60)}
            if account.retryReason == "allowance",let day,account.budgetDay != day {return now}
            if account.retryReason == "allowance",let day,let allowance,canClaim(account,day:day,limit:allowance) {return now}
            return retry
        }
        return (account.fullChecked ?? account.checked)?.addingTimeInterval(Double(minutes)*60) ?? now
    }
    /// Why a run starts (12 November). Noticing is free and frequent; thinking happens
    /// when something is new. `full` is the configured interval, now the safety net
    /// that also runs learning. `arrival` is new mail, WhatsApp or queued feedback
    /// between full runs, grouped over `arrivalMinutes`. `brief` is a set brief time.
    enum Trigger:Equatable {case manual,full,arrival,brief}
    static let arrivalMinutes = 20
    static func trigger(_ account:PAHeartbeatAccount,now:Date,minutes:Int = defaultMinutes,day:String? = nil,allowance:Int? = nil,manual:Bool = false,briefDue:()->Bool = {false},arrivals:()->Bool = {false})->Trigger? {
        if manual {return .manual}
        if due(account,now:now,minutes:minutes,day:day,allowance:allowance) {return .full}
        // A failed, deferred or allowance-limited run keeps its own retry time.
        guard account.retryAfter == nil,account.phase != "assessing",let checked=account.checked else {return nil}
        if briefDue() {return .brief}
        guard now.timeIntervalSince(checked) >= Double(arrivalMinutes)*60,arrivals() else {return nil}
        return .arrival
    }
    static func due(_ account: PAHeartbeatAccount, now: Date, minutes:Int = defaultMinutes,day:String? = nil,allowance:Int? = nil) -> Bool {
        nextReview(account,now:now,minutes:minutes,day:day,allowance:allowance) <= now
    }
    enum WaitReason:String {case foreground,sources,allowance}
    static func deferred(_ account:PAHeartbeatAccount,now:Date,reason:WaitReason,calendar:Calendar = .current)->PAHeartbeatAccount {
        var value=account;value.pending=true
        value.phase="idle";value.retryReason=reason.rawValue
        value.retryAfter=reason == .allowance ? calendar.date(byAdding:.day,value:1,to:calendar.startOfDay(for:now)) : now.addingTimeInterval(reason == .foreground ? 60 : 300)
        return value
    }
    static func clearWait(_ account:PAHeartbeatAccount)->PAHeartbeatAccount {
        var value=account;value.retryAfter=nil;value.retryReason=nil;return value
    }
    static func quiet(_ account:PAHeartbeatAccount,fingerprint:String,ready:Set<String>,pending:Bool)->PAHeartbeatAccount {
        var value=clearWait(account)
        value.phase="idle";value.pending=pending;value.fingerprint=fingerprint
        for id in ready where value.mailLanes?[id] != nil {value.mailLanes?[id]?.pending=false}
        return value
    }
    static func failed(_ account:PAHeartbeatAccount,now:Date,minutes:Int = defaultMinutes)->PAHeartbeatAccount {
        var value=account;value.phase="idle";value.pending=true;value.checked=now
        value.retryReason="failure";value.retryAfter=now.addingTimeInterval(Double(minutes)*60)
        return value
    }
    static func suspended(_ account:PAHeartbeatAccount,prior:PAHeartbeatAccount)->PAHeartbeatAccount {
        // Keep completed work/call claims, but a lid/sleep interruption does not
        // consume the due interval or postpone the fresh wake catch-up.
        var value=account;value.phase="idle";value.pending=true
        value.checked=prior.checked;value.fullChecked=prior.fullChecked;value.retryAfter=prior.retryAfter;value.retryReason=prior.retryReason
        return value
    }
    static func interrupted(_ account:PAHeartbeatAccount,now:Date,foreground:Bool,minutes:Int = defaultMinutes)->PAHeartbeatAccount {
        if account.phase == "assessing" { return failed(account,now:now,minutes:minutes) }
        return deferred(account,now:now,reason:foreground ? .foreground : .sources)
    }
    static func needsAssessment(_ account: PAHeartbeatAccount, fingerprint: String, manual: Bool,pendingSources:Bool = false) -> Bool {
        manual || account.phase != "assessing"
    }
    static func callCount(_ account:PAHeartbeatAccount,day:String)->Int { account.budgetDay == day ? account.calls ?? 0 : 0 }
    // Zero disables only the optional daily cap. Calls are still persisted.
    static func callLimit(_ stored:Int?)->Int { guard let stored,stored != 0 else {return 0};return min(96,max(8,stored)) }
    static func canClaim(_ account:PAHeartbeatAccount,day:String,limit:Int)->Bool { limit == 0 || callCount(account,day:day) < limit }
    static func claim(_ account:PAHeartbeatAccount,day:String,limit:Int) throws -> PAHeartbeatAccount {
        let count=callCount(account,day:day)
        guard canClaim(account,day:day,limit:limit) else { throw HeartbeatBudgetExhausted() }
        var value=account;value.budgetDay=day;value.calls=count+1;return value
    }
    static func recovered(_ account: PAHeartbeatAccount,now:Date = .now,minutes:Int = defaultMinutes) -> PAHeartbeatAccount {
        // Recovery starts a new run, never replays an interrupted request. Keep
        // its original timing so repeated launches cannot postpone the next check.
        if account.phase == "assessing" {return failed(account,now:account.checked ?? now,minutes:minutes)}
        if account.phase == "refreshing" {return deferred(account,now:now,reason:.sources)}
        return account
    }
    static func collectingMail(_ account:PAHeartbeatAccount,enabled:Set<String>,ready:Set<String>,issues:[String:String],now:Date)->PAHeartbeatAccount {
        var value=account,lanes=(account.mailLanes ?? [:]).filter{enabled.contains($0.key)}
        for id in enabled {
            var lane=lanes[id] ?? .init();lane.checked=now;lane.issue=issues[id]
            if !ready.contains(id) {lane.pending=true}
            lanes[id]=lane
        }
        value.mailLanes=lanes;return value
    }
    static func completedMail(_ account:PAHeartbeatAccount,fingerprints:[String:String],pending:Set<String>,now:Date,issues:[String:String] = [:])->PAHeartbeatAccount {
        var value=account,lanes=account.mailLanes ?? [:]
        for (id,fingerprint) in fingerprints {
            var lane=lanes[id] ?? .init();lane.assessed=now;lane.fingerprint=fingerprint;lane.pending=pending.contains(id) || issues[id] != nil;lane.issue=issues[id];lanes[id]=lane
        }
        value.mailLanes=lanes;return value
    }
}

struct HeartbeatBudgetExhausted:LocalizedError { var errorDescription:String? { "Daily AI call limit reached. Change it in Settings → Background, or wait until tomorrow. Source collection continues and pending review is kept." } }

/// When a heartbeat outcome still needs the human (12 November, human direction: "if one fails and
/// the next succeeds, that's fine, the alert should go away"). Presentation only; history is kept.
enum PAHeartbeatAlertRules {
    enum Class: Equatable { case alert, quiet, cleared }
    /// The same problem this many heartbeats in a row turns a quiet outcome into an alert.
    static let repeatedFailureAlert = 3
    /// What went wrong in a finished run: each failed stage, and the brief when it wasn't updated.
    static func problems(_ run:PAReviewRun)->Set<String> {
        guard run.finished != nil,run.phase == "failed" else {return []}
        var result=Set((run.steps ?? []).filter{$0.status == "failed"}.map(\.id))
        if run.briefUpdated != true {result.insert("brief")}
        return result
    }
    /// A later run reached a stage when it finished it, skipped it or reported it failing again
    /// (then that newer run carries the problem). Sleep pauses and Stop reach nothing.
    static func reached(_ stage:String,in run:PAReviewRun)->Bool {
        guard run.finished != nil,run.phase != "suspended",run.phase != "interrupted" else {return false}
        if stage == "brief",run.briefUpdated == true {return true}
        if problems(run).contains(stage) {return true}
        return run.steps?.first{$0.id == stage}.map{["done","skipped","failed"].contains($0.status)} ?? false
    }
    static func cleared(_ run:PAReviewRun,history:[PAReviewRun])->Bool {
        let later=history.filter{$0.id != run.id && $0.started > run.started}
        let open=problems(run)
        return !open.isEmpty && open.allSatisfy{stage in later.contains{reached(stage,in:$0)}}
    }
    /// The runs in a row, ending with this one, that share one of its problems, and the problems
    /// they all share. Sleep pauses and Stop neither count nor break the run.
    static func streak(_ run:PAReviewRun,history:[PAReviewRun])->(count:Int,shared:Set<String>) {
        var shared=problems(run)
        guard !shared.isEmpty else {return (0,[])}
        let earlier=history.filter{$0.id != run.id && $0.started < run.started && $0.finished != nil && $0.phase != "suspended" && $0.phase != "interrupted"}.sorted{$0.started > $1.started}
        var count=1
        for value in earlier {
            let overlap=shared.intersection(problems(value))
            guard !overlap.isEmpty else {break}
            shared=overlap;count += 1
        }
        return (count,shared)
    }
    /// `needsAction` is the human-action check on the outcome's wording (sign in, usage and so on).
    static func classify(_ run:PAReviewRun,history:[PAReviewRun],needsAction:Bool)->Class {
        if problems(run).isEmpty {return .quiet}
        if cleared(run,history:history) {return .cleared}
        if needsAction || streak(run,history:history).count >= repeatedFailureAlert {return .alert}
        return .quiet
    }
    static let plainStage=["sources":"Getting your saved context ready","feedback":"Learning from your Review feedback","email":"Email review","learning":"Updating memory","suggestions":"Preparing suggestions"]
    /// Short ordinary wording for a repeated heartbeat problem; no internal stage names or raw errors.
    static func repeatedMessage(_ run:PAReviewRun,history:[PAReviewRun])->String {
        let (count,shared)=streak(run,history:history)
        let stages=PAHeartbeatRules.stages().map(\.id).filter{shared.contains($0) && $0 != "brief"}.compactMap{plainStage[$0]}
        let what=shared.contains("brief") ? "Today’s brief hasn’t updated" : stages.count == 1 ? stages[0]+" hasn’t worked" : "Some background checks haven’t worked"
        return what+" in the last \(count) heartbeats. Saved work is kept and the next heartbeat tries again. If it keeps happening, check AI access in Settings."
    }
    /// The part of a run's failure that asks the human to act, without its stage label.
    static func actionText(_ failure:String?,needsAction:(String)->Bool)->String? {
        guard let failure else {return nil}
        let labels=["Feedback: ","Memory: ","Email review: ","Suggestions: "]
        return failure.components(separatedBy:" · ").map{part in labels.first{part.hasPrefix($0)}.map{String(part.dropFirst($0.count))} ?? part}.first(where:needsAction)
    }
}
