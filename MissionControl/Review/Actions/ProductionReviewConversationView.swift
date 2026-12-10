import SwiftUI

struct ProductionReviewConversationView:View {
    @Bindable var model:DashboardModel
    let conversationID:UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePalette) private var palette
    @State private var rows:[ReviewPreparedRow]=[]
    @State private var rowGroups:[[ReviewPreparedRow]]=[]
    @State private var selected=Set<String>()
    @State private var preparing=true
    @State private var draft=""
    /// Saving the draft rewrote the whole Review work record on every key; it now saves after a short pause
    /// (as the chat's drafts do) and when the sheet closes.
    @State private var draftSave:Task<Void,Never>?
    /// The reply option just copied ("row id:option index"), shown as Copied for a moment.
    @State private var copied:String?
    /// The row whose evidence popover is open (right-click → Source evidence).
    @State private var evidenceRow:String?
    /// A Calendar removal waiting for its confirmation: removal has no Undo in 3PO.
    @State private var confirmingRemoval:ReviewPreparedRow?
    /// The action whose Edit box is open, and what the human has typed in it.
    @State private var editingRow:String?
    @State private var editText=""
    @FocusState private var composerFocused:Bool
    private var conversation:AssistantConversation? {model.assistant.conversation(conversationID)}
    /// No saved suggestion for this source: the sheet is a plain conversation about it.
    private var quickChat:Bool {!preparing && rows.isEmpty}
    private var jobs:[ReviewWorkJob] {model.reviewWork.jobs(model.inference.activeID,conversation:conversationID)}
    private var usable:Bool {model.reviewConversationAvailable(conversationID)}
    private var displayedRows:[ReviewPreparedRow] {rowGroups.compactMap {group in
        group.first(where:isSaved) ?? group.first(where:isReserved) ?? group.first(where:{selected.contains($0.id)}) ?? group.first
    }}
    private func payload(_ row:ReviewPreparedRow)->ReviewPreparedPayload? {row.action.flatMap{try? JSONDecoder().decode(ReviewPreparedPayload.self,from:$0.payload)}}
    /// Reply drafts show as copyable options; everything else is an action with its own button.
    private var replyRows:[ReviewPreparedRow] {displayedRows.filter{payload($0)?.localDraft != nil}}
    private var actionRows:[ReviewPreparedRow] {displayedRows.filter{payload($0)?.localDraft == nil}}
    private var sourceMessage:MailMessage? {
        guard let conversation,conversation.reviewSourceKind ?? "mail" == "mail",let id=conversation.reviewMessageID else {return nil}
        return model.mailData.messages.first{$0.id == id && (conversation.reviewAccountID == nil || $0.accountID == conversation.reviewAccountID)}
    }
    private var sourceSummary:EmailSummary? {sourceMessage.flatMap{message in model.emailSummaries.records.first{$0.id == message.id && $0.registration == model.inference.activeID}}}
    private var turns:[AssistantTurn] {conversation?.turns.filter{$0.role == "user" || ($0.deliveryID == nil && $0.role == "assistant")} ?? []}
    private var opening:String {
        if let id=conversation?.reviewMessageID,let summary=model.emailSummaries.records.first(where:{$0.id == id && $0.registration == model.inference.activeID}) {return summary.summary}
        return conversation?.turns.first(where:{$0.deliveryID != nil})?.content ?? "Review the suggested actions below."
    }
    /// The Review card this page belongs to, while it is still in the inbox.
    private var inboxItem:ReviewInboxItemCard? {
        guard let conversation,conversation.reviewSourceKind ?? "mail" == "mail",let id=conversation.reviewMessageID else {return nil}
        return model.reviewInbox.items.first{$0.exploreCard.message.id == id || $0.group.cardMailIDs.contains(id)}
    }
    private var inboxRecords:[PADiscovery] {
        let ids=Set(rows.map(\.id))
        return model.reviewInbox.standaloneDiscoveries.filter{ids.contains($0.id)}
    }
    private var inReview:Bool {inboxItem != nil || !inboxRecords.isEmpty}
    private var doneBlocked:Bool {model.writing || model.storageOwnershipBlocked || jobs.contains{$0.pending}}
    /// Done means the human has dealt with the item: the same reversible dismissal as the card's
    /// own Dismiss, then the page closes. Close (or Escape) leaves the item in Review.
    private func finishItem() {
        if inReview {
            guard !doneBlocked else {return}
            if let item=inboxItem {model.dismissReviewItem(item)} else {for record in inboxRecords {model.proactive.dismiss(record,model:model)}}
        }
        dismiss()
    }
    private var completedCount:Int {
        let approvalIDs=Set(jobs.flatMap{$0.actions.filter{$0.phase == .saved}.map(\.id)})
        let oldRows=rows.filter{row in model.proactive.state.records.first{$0.id == row.id}.map(model.reviewDiscoveryCompleted) == true}.map(\.id)
        return approvalIDs.union(oldRows).count+jobs.filter{$0.mode == .conversation}.reduce(0){$0+($1.conversationActionCount ?? 0)}
    }
    var body:some View {
        VStack(spacing:0) {
            HStack(alignment:.top,spacing:14) {
                VStack(alignment:.leading,spacing:5) {
                    Text(conversation?.title ?? "Review item").font(.title3.weight(.semibold)).lineLimit(2)
                    if let sourceMessage {ReviewSourceLine(details:.email(sourceMessage))}
                }
                Spacer(minLength:8)
                if let message=sourceMessage {
                    if let summary=sourceSummary {ReviewFeedbackButton(model:model,topic:message.subject,email:.init(message:message,summary:summary),isCurrent:{model.emailSummaries.feedbackSourceCurrent(message,summary:summary,model:model)})}
                    Button("View email") {dismiss();model.select(message)}.controlSize(.small)
                }
                if inReview {Button("Close") {dismiss()}.help("Close this page and keep the item in Review. Anything 3PO is doing for it carries on.")}
                Button("Done") {finishItem()}.buttonStyle(.borderedProminent).disabled(inReview && doneBlocked)
                    .help(!inReview ? "Close this page." : doneBlocked ? "3PO is still working on this. Close keeps it in Review." : "You’ve dealt with this: clear it from Review and close. Undo is in Review.")
            }.padding(.horizontal,22).padding(.vertical,16)
            Divider()
            if usable {
                ScrollViewReader {scroll in
                    ScrollView {
                        VStack(alignment:.leading,spacing:16) {
                            Text(PAProse.display(opening)).font(.callout).lineSpacing(4).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                                .contextMenu {
                                    if let evidence=sourceSummary?.evidence,!evidence.isEmpty {Button("Source evidence") {evidenceRow="summary"}}
                                    if let message=sourceMessage {Button("View email") {dismiss();model.select(message)}}
                                }
                                .popover(isPresented:showsEvidence("summary"),arrowEdge:.bottom) {evidencePanel(sourceSummary?.evidence ?? "")}
                            if completedCount > displayedRows.filter(isSaved).count {Label("\(completedCount) action\(completedCount == 1 ? "" : "s") completed",systemImage:"checkmark.circle.fill").font(.callout.weight(.semibold)).foregroundStyle(palette[.accent])}
                            if preparing {HStack {ProgressView().controlSize(.small);Text("Preparing saved actions…").font(.caption).foregroundStyle(.secondary)}}
                            if quickChat,turns.isEmpty,completedCount == 0 {Text("3PO has no suggested actions for this. Ask it to do something, such as adding a reminder, planning a task or drafting a reply.").font(.caption).foregroundStyle(.secondary)}
                            if !replyRows.isEmpty {
                                Text(replyRows.contains{isSaved($0)} ? "Replies · copied" : "Replies").font(.caption).foregroundStyle(.secondary)
                                ForEach(replyRows) {row in replyOptions(row)}
                            }
                            if !actionRows.isEmpty {
                                Text("Actions").font(.caption).foregroundStyle(.secondary).padding(.top,replyRows.isEmpty ? 0 : 2)
                                VStack(spacing:0) {
                                    ForEach(Array(actionRows.enumerated()),id:\.element.id) {index,row in
                                        if index > 0 {Divider().opacity(0.5)}
                                        actionRow(row)
                                    }
                                }
                            }
                            ForEach(turns) {turn in
                                VStack(alignment:.leading,spacing:5) {
                                    Text(turn.role == "user" ? "You" : "3PO").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    Text(PAProse.display(turn.content.isEmpty ? "Thinking…" : turn.content)).font(.callout).lineSpacing(3).textSelection(.enabled)
                                    AssistantActionApprovalView(model:model,conversationID:conversationID,turn:turn)
                                    AssistantLearnedRuleView(model:model,turn:turn)
                                    if let errors=turn.unresolvedToolErrors,!errors.isEmpty {Label(errors.reduce(into:[String]()){if !$0.contains($1) {$0.append($1)}}.joined(separator:" · "),systemImage:"exclamationmark.circle").font(.caption).foregroundStyle(.orange)}
                                    if turn.completed,turn.id == turns.last?.id,let choices=turn.choices {
                                        HStack {ForEach(choices,id:\.self) {choice in Button(choice) {send(choice)}}}.controlSize(.small)
                                    }
                                }.padding(13).frame(maxWidth:.infinity,alignment:.leading).background(palette[.accent].opacity(turn.role == "user" ? 0.12 : 0.05),in:RoundedRectangle(cornerRadius:12))
                            }
                            // Historical diagnostics stay available without overwhelming the conversation.
                            if let job=jobs.last,job.pending {jobRow(job)}
                            let history=jobs.filter{[ReviewWorkPhase.partial,.failed,.interrupted,.uncertain,.stopped].contains($0.phase)}
                            if !history.isEmpty {
                                DisclosureGroup("Earlier requests (\(history.count))") {ForEach(history) {job in jobRow(job)}}.font(.caption).foregroundStyle(.secondary)
                            }
                            Color.clear.frame(height:1).id("end")
                        }.padding(22)
                    }.onChange(of:jobs.map{String(describing:$0.phase)}) {scroll.scrollTo("end",anchor:.bottom)}
                }
                Divider()
                VStack(alignment:.leading,spacing:8) {
                    if model.heartbeat.busy {Label("Your reply will run after the heartbeat finishes",systemImage:"clock").font(.caption).foregroundStyle(.secondary)}
                    if let error=model.reviewWork.error {Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled)}
                    HStack(alignment:.bottom,spacing:10) {
                        TextField(quickChat ? "Ask 3PO to do something with this…" : "Ask for a change, or reply…",text:$draft,axis:.vertical).textFieldStyle(.plain).lineLimit(1...4).focused($composerFocused).padding(12).background(palette[.widget],in:RoundedRectangle(cornerRadius:11)).overlay(RoundedRectangle(cornerRadius:11).stroke(palette[.border].opacity(0.65))).onSubmit {sendDraft()}
                        Button {sendDraft()} label:{Image(systemName:"arrow.up").font(.headline).frame(width:30,height:30)}.buttonStyle(.borderedProminent).clipShape(Circle()).disabled(draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !model.reviewWork.readable).accessibilityLabel("Send Review reply")
                    }
                    Text("You can leave this review while 3PO works. This conversation stays with this source.").font(.caption2).foregroundStyle(.secondary)
                }.padding(18)
            } else {ContentUnavailableView("Source access changed",systemImage:"lock",description:Text("Enable this source in 3PO’s settings to view its saved review conversation.")).frame(maxWidth:.infinity,maxHeight:.infinity)}
        }.frame(width:700,height:model.reviewSheetHeight).foregroundStyle(palette[.text]).background(palette[.canvas]).tint(palette[.accent])
        .task {
            draft=model.reviewWork.draft(model.inference.activeID,conversation:conversationID)
            guard let conversation,let source=model.reviewSource(conversation),usable else {preparing=false;return}
            let oldPlan=model.reviewWork.plan(model.inference.activeID,conversation:conversationID)
            if let oldPlan {load(oldPlan)}
            let records=model.reviewActionRecords(source)
            let seen=Set(oldPlan?.seenProposalIDs ?? oldPlan?.actions.map(\.id) ?? [])
            let upgrading=oldPlan != nil && oldPlan?.presentationVersion == nil
            let additions=records.filter{record in
                !rows.contains(where:{$0.id == record.id}) && (oldPlan == nil || (upgrading ? record.nativeTarget != nil || ["project","reply"].contains(record.kind) : oldPlan?.unpreparedProposalIDs?.contains(record.id) == true || (oldPlan?.seenProposalIDs != nil && !seen.contains(record.id))))
            }
            // Seen identities distinguish later heartbeat additions from suggestions
            // the human removed while editing this plan in its conversation.
            if oldPlan == nil || oldPlan?.presentationVersion != ReviewSelectionRules.version || oldPlan?.seenProposalIDs == nil || !additions.isEmpty {
                for record in additions {
                    let captured=model.reviewSummaryDraft(source)?.id == record.id
                    let row=await model.prepareReviewRow(record,capturedDraft:captured)
                    guard !Task.isCancelled,usable else {preparing=false;return}
                    rows.append(row)
                }
                var plan=ReviewWorkPlan(conversationID:conversationID,scope:model.reviewWorkScope(),source:source,actions:rows.compactMap(\.action),selected:selected.sorted())
                plan.presentationVersion=ReviewSelectionRules.version;plan.seenProposalIDs=seen.union(records.map(\.id)).sorted();plan.unpreparedProposalIDs=rows.filter{$0.action == nil}.map(\.id)
                if !model.reviewWork.savePlan(plan,expected:oldPlan?.revision),let current=model.reviewWork.plan(model.inference.activeID,conversation:conversationID) {load(current)}
            }
            rowGroups=DashboardModel.reviewRowGroups(rows)
            preparing=false
            if rows.isEmpty {composerFocused=true}
        }.onChange(of:draft) {_,value in
            draftSave?.cancel()
            let registration=model.inference.activeID
            draftSave=Task {@MainActor in
                do {try await Task.sleep(for:.milliseconds(400))} catch {return}
                draftSave=nil
                guard model.reviewWork.draft(registration,conversation:conversationID) != value else {return}
                model.reviewWork.setDraft(value,registration:registration,conversation:conversationID)
            }
        }
        .onDisappear {
            guard draftSave != nil else {return}
            draftSave?.cancel();draftSave=nil
            guard model.reviewWork.draft(model.inference.activeID,conversation:conversationID) != draft else {return}
            model.reviewWork.setDraft(draft,registration:model.inference.activeID,conversation:conversationID)
        }
        .onChange(of:model.reviewWork.plan(model.inference.activeID,conversation:conversationID)?.revision) {if let plan=model.reviewWork.plan(model.inference.activeID,conversation:conversationID) {load(plan)}}
        .onExitCommand {dismiss()}
        .confirmationDialog("Remove this Calendar occurrence?",isPresented:Binding(get:{confirmingRemoval != nil},set:{if !$0 {confirmingRemoval=nil}}),presenting:confirmingRemoval) {row in
            Button("Remove",role:.destructive) {approve(row)}
            Button("Cancel",role:.cancel) {}
        } message:{row in Text(PAProse.display(row.title)+"\nRemoval cannot be undone in 3PO.")}
    }
    private func isSaved(_ row:ReviewPreparedRow)->Bool {
        model.proactive.state.records.first{$0.id == row.id}.map(model.reviewDiscoveryCompleted) == true || jobs.contains{$0.actions.contains{$0.id == row.id && $0.phase == .saved}}
    }
    private func isReserved(_ row:ReviewPreparedRow)->Bool {
        model.reviewWork.reserved(row.id,registration:model.inference.activeID)
    }
    private func showsEvidence(_ id:String)->Binding<Bool> {
        Binding(get:{evidenceRow == id},set:{if !$0,evidenceRow == id {evidenceRow=nil}})
    }
    /// Evidence stays out of the way: right-click a reply, an action or the summary to see it.
    private func evidencePanel(_ text:String)->some View {
        VStack(alignment:.leading,spacing:10) {
            Text("Source evidence").font(.headline)
            Text(PAProse.display(text)).font(.callout).textSelection(.enabled)
        }.padding(16).frame(width:420,alignment:.leading).fixedSize(horizontal:false,vertical:true)
    }
    private func working(_ row:ReviewPreparedRow)->Bool {jobs.contains{$0.pending && $0.actions.contains{$0.id == row.id}}}
    /// One reply draft, shown as its options side by side, each with its own Copy.
    private func replyOptions(_ row:ReviewPreparedRow)->some View {
        let options=EmailReplyOptionRules.options(payload(row)?.localDraft ?? "")
        return LazyVGrid(columns:[GridItem(.adaptive(minimum:options.count > 1 ? 280 : 500),spacing:12,alignment:.top)],alignment:.leading,spacing:12) {
            ForEach(options) {option in
                let key=row.id+":"+String(option.id)
                VStack(alignment:.leading,spacing:8) {
                    HStack(spacing:8) {
                        Text(option.heading(of:options.count)).font(.callout.weight(.medium)).lineLimit(1)
                        Spacer(minLength:4)
                        Button {copy(option,key:key)} label:{Label(copied == key ? "Copied" : "Copy",systemImage:copied == key ? "checkmark" : "doc.on.doc")}
                            .controlSize(.small).foregroundStyle(copied == key ? Color.green : palette[.text])
                            .help("Copy this reply to paste into Mail. Nothing is sent.")
                    }
                    Text(PAProse.display(option.text)).font(.callout).foregroundStyle(palette[.text].opacity(0.75)).lineSpacing(2).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                }.padding(13).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                .background(palette[.widget],in:RoundedRectangle(cornerRadius:11)).overlay(RoundedRectangle(cornerRadius:11).stroke(palette[.border].opacity(0.45)))
            }
        }
        .contextMenu {if payload(row)?.proposal.evidence.isEmpty == false {Button("Source evidence") {evidenceRow=row.id}}}
        .popover(isPresented:showsEvidence(row.id),arrowEdge:.bottom) {evidencePanel(payload(row)?.proposal.evidence ?? "")}
    }
    private func copy(_ option:EmailReplyOption,key:String) {
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(option.text,forType:.string) else {return}
        copied=key
        Task {@MainActor in
            try? await Task.sleep(for:.seconds(1.6))
            if copied == key {copied=nil}
        }
    }
    private func actionRow(_ row:ReviewPreparedRow)->some View {
        let payload=payload(row)
        return ReviewActionRowView(row:row,verb:ReviewActionVerb.label(payload),removal:payload?.nativeOperation == "remove",saved:isSaved(row),working:working(row),reserved:isReserved(row),edit:model.reviewWork.readable ? {editText="";editingRow=row.id} : nil) {
            if payload?.nativeOperation == "remove" {confirmingRemoval=row} else {approve(row)}
        }
        .contextMenu {
            if !isSaved(row),!isReserved(row),model.reviewWork.readable {Button("Edit…") {editText="";editingRow=row.id}}
            if payload?.proposal.evidence.isEmpty == false {Button("Source evidence") {evidenceRow=row.id}}
        }
        .popover(isPresented:Binding(get:{editingRow == row.id},set:{if !$0,editingRow == row.id {editingRow=nil}}),arrowEdge:.bottom) {editPanel(row)}
        .popover(isPresented:showsEvidence(row.id),arrowEdge:.bottom) {evidencePanel(payload?.proposal.evidence ?? "")}
    }
    /// Edit asks for the change in the human's own words and sends it to this conversation, which
    /// updates the prepared action (or makes the change itself) as a typed request would.
    private func editPanel(_ row:ReviewPreparedRow)->some View {
        let title=PAProse.display(row.title)
        let submit={
            let text=editText.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !text.isEmpty else {return}
            editingRow=nil
            send(ReviewActionVerb.editRequest(title:title,change:text))
        }
        return VStack(alignment:.leading,spacing:10) {
            Text("Change “"+title+"”").font(.headline).lineLimit(2)
            TextField("For example: Friday at 3pm",text:$editText).textFieldStyle(.roundedBorder).onSubmit(submit)
            HStack {
                Text("3PO updates the action; you still approve it.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Change",action:submit).keyboardShortcut(.defaultAction).disabled(editText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.padding(16).frame(width:380)
    }
    /// The button on a row is the human's approval of that one displayed action; it runs through
    /// the same Review job, receipts and Undo as before, and the page stays open.
    private func approve(_ row:ReviewPreparedRow) {
        guard let action=row.action,!preparing,model.reviewWork.readable,!isSaved(row),!isReserved(row) else {return}
        _=model.submitReview("yes",conversationID:conversationID,actions:[action],focus:[],selectionActive:true)
    }
    private func jobRow(_ job:ReviewWorkJob)->some View {
        VStack(alignment:.leading,spacing:8) {
            Label(job.phase == .queued ? "Queued: "+job.human : job.phase == .running ? "3PO is working…" : job.message ?? job.phase.rawValue,systemImage:job.pending ? "clock" : "exclamationmark.circle").font(.callout)
            if let error=job.error {Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled)}
            ForEach(job.actions.filter{$0.phase == .failed || $0.phase == .uncertain}) {action in
                Label(PAProse.display(action.title)+" · "+(action.phase == .uncertain ? "Save needs checking" : "Failed"),systemImage:"exclamationmark.circle").font(.caption.weight(.medium)).foregroundStyle(.orange)
            }
            HStack {
                if job.pending {Button("Stop") {model.reviewWork.stop(job.id)}}
                if [.partial,.failed,.interrupted,.uncertain,.stopped].contains(job.phase) {
                    Button("Check saved receipts") {_=model.reviewWork.reconcile(job.id,runtime:model.reviewWorkRuntime())}
                    if !job.actions.contains(where:{$0.phase == .uncertain || $0.phase == .working}),model.reviewWork.activeID != job.id,job.phase != .uncertain {
                        Button("Retry remaining work") {if model.reviewWork.retry(job.id) {model.scheduleReviewWork()}}
                    }
                }
                Spacer()
            }.controlSize(.small)
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(Color.orange.opacity(job.pending ? 0.04 : 0.08),in:RoundedRectangle(cornerRadius:11))
    }
    private func load(_ plan:ReviewWorkPlan) {
        let unresolved=rows.filter{$0.action == nil && plan.unpreparedProposalIDs?.contains($0.id) == true}
        rows=plan.actions.compactMap(model.reviewPlanRow)+unresolved
        rowGroups=DashboardModel.reviewRowGroups(rows)
        selected=ReviewSelectionRules.initial(plan)
    }
    private func sendDraft() {send(draft)}
    /// Typed replies go to the conversation as they are; actions are approved with their own buttons.
    private func send(_ text:String) {
        if model.submitReview(text,conversationID:conversationID,actions:[],focus:[]) {draft=""}
    }
}

/// The verb on an action's button, from what was captured for it.
enum ReviewActionVerb {
    static func label(_ payload:ReviewPreparedPayload?)->String {
        guard let payload else {return "Do it"}
        if payload.nativeOperation == "remove" {return "Remove"}
        if payload.nativeOperation == "change" || payload.projectBaseline != nil {return "Change date"}
        if let request=payload.nativeRequest {return request.kind == .event ? "Add event" : "Add reminder"}
        if let project=payload.project {return project.kind == .task ? "Add task" : "Create project"}
        return "Do it"
    }
    /// What Edit sends to the item's conversation: the action by its title, then the human's words.
    static func editRequest(title:String,change:String)->String {"Change “"+title+"”: "+change}
    static func done(_ verb:String)->String {
        switch verb {
        case "Remove": "Removed"
        case "Change date": "Changed"
        case "Create project": "Created"
        default: "Added"
        }
    }
}

/// One prepared action on a Review item's page: what it would do, Approve, and Edit to ask for a change first.
/// Once its save completes the row turns green in place with a tick, matching an accepted
/// suggestion in chat.
struct ReviewActionRowView:View {
    var row:ReviewPreparedRow
    var verb:String
    var removal:Bool
    var saved:Bool
    var working:Bool
    var reserved:Bool
    var edit:(()->Void)?
    var act:()->Void
    @Environment(\.workspacePalette) private var palette
    private var motion=MotionPreference()
    init(row:ReviewPreparedRow,verb:String,removal:Bool,saved:Bool,working:Bool,reserved:Bool,edit:(()->Void)?=nil,act:@escaping ()->Void) {self.row=row;self.verb=verb;self.removal=removal;self.saved=saved;self.working=working;self.reserved=reserved;self.edit=edit;self.act=act}
    /// The first line of the prepared detail is the date or deadline; the explanation after it
    /// repeats the summary above, so the row keeps to that first line.
    private var detail:String {
        let first=PAProse.display(row.detail).split(whereSeparator:\.isNewline).first.map(String.init) ?? ""
        return [row.destination,first].filter{!$0.isEmpty}.joined(separator:" · ")
    }
    var body:some View {
        HStack(alignment:.center,spacing:12) {
            VStack(alignment:.leading,spacing:3) {
                Text(PAProse.display(row.title)).font(.callout.weight(.medium)).lineLimit(2)
                if !detail.isEmpty {Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)}
                if let error=row.error,!saved {Text(error).font(.caption).foregroundStyle(.orange)}
            }
            Spacer(minLength:8)
            if saved {Label(ReviewActionVerb.done(verb),systemImage:"checkmark.circle.fill").font(.callout.weight(.medium)).foregroundStyle(Color.green).transition(.scale(scale:0.8).combined(with:.opacity))}
            else if working {HStack(spacing:6) {ProgressView().controlSize(.small);Text("Working…").font(.caption).foregroundStyle(.secondary)}}
            else if reserved {Text("See below").font(.caption).foregroundStyle(.orange).help("This action was tried and needs checking. Its request is shown below.")}
            else if row.action != nil {
                if let edit {Button("Edit",action:edit).buttonStyle(.borderless).help("Ask 3PO to change this before you approve it, for example its date.")}
                Button("Approve",role:removal ? .destructive : nil,action:act).help(verb)
            }
        }.padding(.vertical,10).padding(.horizontal,saved ? 10 : 0).frame(maxWidth:.infinity,alignment:.leading)
        .background(saved ? Color.green.opacity(0.1) : Color.clear,in:RoundedRectangle(cornerRadius:9))
        .contentShape(Rectangle())
        .animation(motion.animation(.smooth(duration:0.3)),value:saved)
    }
}
