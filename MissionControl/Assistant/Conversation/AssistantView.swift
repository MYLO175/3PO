import SwiftUI
import AppKit

/// Unchanged historical replies do not parse Markdown again for each streamed word; a completed
/// reply's blocks are cached, so redrawing its row does not parse it again either.
struct AssistantReplyText:View,Equatable {
    var content:String
    var completed:Bool
    var errors:[String]? = nil
    var body:some View {
        let displayed=PAProse.display(PAIntentFailure.correctedLegacyReply(content,errors:errors))
        ChatMarkdownView(document:ChatMarkdown.document(displayed,cached:completed))
            .textSelection(.enabled).lineSpacing(3)
    }
}

/// Source controls keep observing their current services inside this subtree;
/// unchanged completed rows skip rebuilding on another row's streamed text.
private struct AssistantTranscriptRowContent<Content: View>: View, Equatable {
    var key: AssistantTranscriptRenderKey
    var colors: [WorkspaceColorRole: Color]
    var content: () -> Content
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key && lhs.colors == rhs.colors }
    var body: some View { content() }
}

/// A selected original chat has a nil session ID; a nil selection means the current chat.
private struct AssistantHistorySelection: Equatable {
    var sessionID: UUID?
}

private struct AssistantChatHistoryView: View {
    var entries: [AssistantChatHistoryEntry]
    var select: (AssistantChatHistoryEntry) -> Void
    var close: () -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text("Chat history").font(.title2.weight(.semibold))
                Spacer()
                Button("Done",action:close).keyboardShortcut(.cancelAction)
            }
            Text("Earlier chats stay saved. The assistant can search them when useful; they are not included in every reply.").font(.callout).foregroundStyle(.secondary)
            if entries.isEmpty {
                ContentUnavailableView("No earlier chats",systemImage:"clock.arrow.circlepath",description:Text("Start a new chat to keep the current conversation here."))
            } else {
                ScrollView {
                LazyVStack(alignment:.leading,spacing:8) {
                ForEach(entries) { entry in
                    Button { select(entry) } label: {
                        HStack {
                        VStack(alignment:.leading,spacing:4) {
                            Text(entry.title).lineLimit(2)
                            Text(entry.started.formatted(date:.abbreviated,time:.shortened)).font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                        Image(systemName:"chevron.right").foregroundStyle(.secondary)
                        }.padding(.vertical,8).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("pa-history-session-"+entry.id)
                    Divider()
                }
                }
                }
            }
        }.padding(20).frame(width:480,height:420)
    }
}

struct AssistantActionApprovalView:View {
    private var motion=MotionPreference()
    @Environment(\.workspacePalette) private var palette
    @Bindable var model:DashboardModel
    var conversationID:UUID
    var turn:AssistantTurn
    var body:some View {
        if let proposals=turn.actionApprovals,!proposals.isEmpty {
            let available=proposals.allSatisfy{PAToolSession.approvalAvailable($0,model:model)}
            let done=proposals.allSatisfy{$0.phase == .completed}
            let shape=RoundedRectangle(cornerRadius:16,style:.continuous)
            VStack(alignment:.leading,spacing:10) {
                Text(done ? "Done" : "Proposed actions").font(.system(size:10,weight:.bold)).tracking(1.2).textCase(.uppercase)
                    .foregroundStyle(done ? Color.green : palette[.accent])
                if available {
                    ForEach(proposals) {proposal in
                        VStack(alignment:.leading,spacing:5) {
                            ForEach(Array(proposal.outline.enumerated()),id:\.offset) {_,line in
                                Label(PAProse.display(line),systemImage:proposal.phase == .completed ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(proposal.phase == .completed ? Color.green : Color.primary)
                            }
                            let notes=proposal.details.filter{$0.hasPrefix("Notes:") || $0.contains(" · Notes:")}
                            ForEach(Array(proposal.details.filter{!notes.contains($0)}.enumerated()),id:\.offset) {_,detail in Text(PAProse.display(detail)).font(.caption).textSelection(.enabled)}
                            if !notes.isEmpty {DisclosureGroup("Notes") {ForEach(Array(notes.enumerated()),id:\.offset) {_,detail in Text(PAProse.display(detail)).textSelection(.enabled)}}.font(.caption)}
                            if let result=proposal.result {Text(PAProse.display(result)).font(.caption).foregroundStyle(proposal.phase == .completed ? Color.green : Color.red)}
                            if proposal.phase == .dismissed {Text("Dismissed").font(.caption).foregroundStyle(.secondary)}
                            if proposal.phase == .attempted {Text(model.assistant.busy && model.assistant.requestTurnID == turn.id ? "Saving…" : "This save needs checking before another attempt.").font(.caption).foregroundStyle(.orange)}
                        }
                    }
                    if proposals.contains(where:{$0.phase == .pending}) && !proposals.contains(where:{$0.phase == .attempted || $0.phase == .failed}) {
                        HStack {
                            Button("Approve actions",systemImage:"checkmark") {model.approveChatActions(conversationID:conversationID,responseID:turn.id)}.buttonStyle(.borderedProminent).tint(palette[.accent])
                            Button("Dismiss") {model.dismissChatActions(conversationID:conversationID,responseID:turn.id)}.buttonStyle(.bordered)
                        }.buttonBorderShape(.capsule).disabled(model.assistant.busy || model.inference.foregroundBusy || !model.heartbeat.deviceAvailable)
                    }
                } else {Text("These proposed actions are unavailable under the current account or source choices.").font(.caption).foregroundStyle(.secondary)}
            }.padding(.horizontal,14).padding(.vertical,12).frame(maxWidth:.infinity,alignment:.leading)
                .background(done ? Color.green.opacity(0.1) : palette[.widget].opacity(0.7),in:shape)
                .overlay(shape.strokeBorder(done ? Color.green.opacity(0.45) : palette[.text].opacity(0.09)))
                .animation(motion.animation(.easeInOut(duration:0.4)),value:done)
        }
    }
}

#if DEBUG
struct ChatApprovalPreview:View {
    @Bindable var model:DashboardModel
    @State private var seeded=false
    var body:some View {
        AssistantPanel(model:model,assistant:model.assistant,readingMode:.constant(false))
            .padding(20).frame(minWidth:650,minHeight:600).preferredColorScheme(.dark)
            .task {
                guard !seeded else {return};seeded=true
                // The preview has no saved account; an in-memory fictional owner lets the sample chat open.
                if model.inference.activeID.isEmpty {model.inference.useChatGPTForFictionalEvaluation();model.chatGPT.activeID="fictional-chat-preview"}
                do {model.assistant.seedChatApprovalPreview(try await ReviewInboxEvaluation.chatApprovalFixture(model))}
                catch {model.assistant.error=error.localizedDescription}
            }
    }
}
#endif

struct AssistantPanel: View {
    @Environment(\.workspacePalette) private var palette
    @Bindable var model: DashboardModel
    @Bindable var assistant: AssistantService
    @Binding var readingMode: Bool
    var supportsReadingMode = true
    var widgetID: UUID? = nil
    var configuration: Binding<WidgetConfiguration>? = nil
    /// Set when this is the floating quick-ask pill: only that opening's messages, no tile extras,
    /// and Escape closes the pill.
    var quickAsk: QuickAskSession? = nil
    /// The pill's messages area fits what it shows, up to a limit, then scrolls.
    @State private var quickTranscriptHeight: CGFloat = 0
    @State private var showRename = false
    @State private var composerFocused = false
    @State private var historySelection: AssistantHistorySelection?
    @State private var historyEntries: [AssistantChatHistoryEntry] = []
    @State private var showHistory = false
    private var selectedID: UUID? { assistant.feed?.id }
    private var selectedTopicID:UUID? { nil }
    private var currentSessionID: UUID? { assistant.feed?.chatSession?.id }
    private var displayedSessionID: UUID? {
        if let historySelection { return historySelection.sessionID }
        return currentSessionID
    }
    private var viewingHistory: Bool { historySelection != nil }
    private var focusAreas:[LifeArea] {
        if configuration == nil { return LifeFocusRules.normalised(assistant.standaloneFocusSelections[model.inference.activeID] ?? []) }
        if let saved=configuration?.wrappedValue.lifeFocusSelections?[model.inference.activeID] { return LifeFocusRules.normalised(saved) }
        let legacy=configuration?.wrappedValue.paTopicSelections?[model.inference.activeID].flatMap(UUID.init(uuidString:))
        return assistant.conversation(legacy)?.notebookAreas ?? []
    }
    private var focusBinding:Binding<[LifeArea]> { Binding(get:{focusAreas},set:{areas in
        guard let configuration else { assistant.standaloneFocusSelections[model.inference.activeID]=areas.map(\.rawValue);return }
        var value=configuration.wrappedValue
        if value.lifeFocusSelections == nil { value.lifeFocusSelections=[:] }
        value.lifeFocusSelections?[model.inference.activeID]=areas.map(\.rawValue);configuration.wrappedValue=value
    }) }
    private var topic: AssistantConversation? { assistant.conversation(selectedTopicID) }
    private var draftKey: UUID? { currentSessionID ?? selectedTopicID ?? selectedID }
    private var sendingHere: Bool { !viewingHistory && assistant.busy && !assistant.profileBusy(selectedTopicID) && assistant.requestConversationID == selectedID && assistant.requestTopicID == selectedTopicID && assistant.requestChatSessionID == currentSessionID }
    private var errorHere: Bool { !viewingHistory && assistant.errorProfileSessionID == nil && (assistant.errorConversationID == nil || (assistant.errorConversationID == selectedID && assistant.errorTopicID == selectedTopicID && assistant.errorChatSessionID == currentSessionID)) }
    private var draft: Binding<String> {
        Binding(get:{ if let widgetID { return assistant.drafts.text(registration:model.inference.activeID,widget:widgetID,conversation:draftKey) }; return assistant.draft },set:{ text in
            let current=widgetID.map{assistant.drafts.text(registration:model.inference.activeID,widget:$0,conversation:draftKey)} ?? assistant.draft
            guard text != current else {return}
            model.heartbeat.noteDraftEditing()
            if let widgetID { assistant.drafts.set(text,registration:model.inference.activeID,widget:widgetID,conversation:draftKey) } else { assistant.draft = text }
        })
    }
    private func turnVisible(_ turn: AssistantTurn) -> Bool {
        guard let delivery = turn.deliveryID else { return true }
        if delivery.hasPrefix("discovery:") {
            guard let record = model.proactive.record(delivery:delivery,model:model) else { return false }
            return model.proactive.visible(record,model:model)
        }
        return true
    }
    private var imageDraftWidget:UUID { widgetID ?? UUID(uuidString:"00000000-0000-0000-0000-000000000001")! }
    private var attachedImages:[ChatImageAttachment] { assistant.drafts.images(registration:model.inference.activeID,widget:imageDraftWidget,conversation:draftKey) }
    private var attachedDocuments:[ChatDocumentAttachment] { assistant.drafts.documents(registration:model.inference.activeID,widget:imageDraftWidget,conversation:draftKey) }
    private var composerEmpty:Bool { draft.wrappedValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && attachedImages.isEmpty && attachedDocuments.isEmpty }
    @State private var imageError:String?
    @State private var composerHeight:CGFloat=22
    /// The message box has wrapped onto more than one line, so mic and send sit underneath the text.
    @State private var composerExpanded=false
    @Namespace private var composerSpace
    /// A single line measures about 22 points; anything taller has wrapped.
    private static let singleLineLimit: CGFloat = 28
    private func pasteImage(_ board:NSPasteboard) { attachImages { try assistant.images.paste(board,registration:$0) } }
    /// Pasted and dropped images go through the same limits, errors and draft save.
    private func attachImages(_ load:(String) throws->[ChatImageAttachment]) {
        let registration=model.inference.activeID,key=draftKey,widget=imageDraftWidget
        var added:[ChatImageAttachment]=[]
        do {
            guard attachedImages.count < ChatImageStore.maxImages else { throw ChatImageFailure.size }
            added=try load(registration)
            guard attachedImages.count+added.count <= ChatImageStore.maxImages else { throw ChatImageFailure.size }
            guard assistant.drafts.setImages(attachedImages+added,registration:registration,widget:widget,conversation:key) else { throw ChatImageFailure.storage }
            imageError=nil;model.heartbeat.noteDraftEditing()
        } catch { added.forEach(assistant.images.discard);imageError=error.localizedDescription }
    }
    @State private var dropTargeted=false
    private var acceptsDrops:Bool { !viewingHistory && assistant.drafts.writable }
    /// Files are read locally, then attached to the draft they were dropped on.
    private func dropFiles(_ source:ChatDropSource) {
        guard acceptsDrops else { return }
        let registration=model.inference.activeID,key=draftKey
        Task { @MainActor in
            let result=await ChatDropIntake.load(source)
            guard model.inference.activeID == registration,draftKey == key,acceptsDrops else { imageError="The chat changed while the files were read. Drop them again.";return }
            imageError=nil
            let images=result.files.filter { ChatDropIntake.kind($0.type) == .image }
            if !images.isEmpty { attachImages { try assistant.images.addAll(images.map(\.data),registration:$0) } }
            let documents=result.files.filter { ChatDropIntake.kind($0.type) == .document }
            if !documents.isEmpty, imageError == nil { attachDocuments(documents) }
            if result.files.isEmpty || result.skipped > 0, imageError == nil {
                imageError=result.files.isEmpty ? ChatDocumentFailure.format.localizedDescription : "Some files couldn’t be attached and were left out."
            }
        }
    }
    /// Text is extracted locally and kept with the draft; it is sent only when the human presses Send.
    private func attachDocuments(_ files:[ChatDroppedFile]) {
        let registration=model.inference.activeID,key=draftKey,widget=imageDraftWidget
        var added:[ChatDocumentAttachment]=[]
        do {
            guard attachedDocuments.count+files.count <= ChatDocumentRules.maxDocuments else { throw ChatDocumentFailure.count }
            for file in files {
                let result=try ChatDocumentExtraction.extract(file)
                added.append(try assistant.documents.add(name:result.name,kind:result.kind,pageCount:result.pageCount,fileBytes:file.data.count,text:result.text,registration:registration))
            }
            guard assistant.drafts.setDocuments(attachedDocuments+added,registration:registration,widget:widget,conversation:key) else { throw ChatDocumentFailure.storage }
            imageError=nil;model.heartbeat.noteDraftEditing()
        } catch { added.forEach(assistant.documents.discard);imageError=error.localizedDescription }
    }
    private func removeDocument(_ document:ChatDocumentAttachment) {
        if assistant.drafts.setDocuments(attachedDocuments.filter{$0.id != document.id},registration:model.inference.activeID,widget:imageDraftWidget,conversation:draftKey) {
            assistant.documents.discard(document);imageError=nil;model.heartbeat.noteDraftEditing()
        }
    }
    private func removeImage(_ image:ChatImageAttachment) {
        if assistant.drafts.setImages(attachedImages.filter{$0.id != image.id},registration:model.inference.activeID,widget:imageDraftWidget,conversation:draftKey) {
            assistant.images.discard(image);imageError=nil;model.heartbeat.noteDraftEditing()
        }
    }
    private func send() {
        guard !viewingHistory else { return }
        let attachments=attachedImages,documents=attachedDocuments
        let value = draft.wrappedValue, contextID = selectedTopicID, key = draftKey, registration = model.inference.activeID
        if assistant.send(model:model,topicID:contextID,prompt:value,focusAreas:focusAreas,images:attachments,documents:documents) {
            transcriptScroll.reset()
            if let widgetID { assistant.drafts.set("",registration:registration,widget:widgetID,conversation:key) } else { assistant.draft = "" }
            _ = assistant.drafts.setImages([],registration:registration,widget:imageDraftWidget,conversation:key)
            _ = assistant.drafts.setDocuments([],registration:registration,widget:imageDraftWidget,conversation:key)
            imageError=nil
            assistant.drafts.flush()
        }
    }
    private func showDraft() {
        assistant.drafts.show(registration:model.inference.activeID,widget:imageDraftWidget,conversation:draftKey)
        imageError=nil
    }
    private func startNewChat() {
        assistant.drafts.flush()
        guard assistant.drafts.error == nil, assistant.newChat() else { return }
        historySelection = nil
        visibleTurnLimit = 40
        transcriptScroll.reset()
        composerFocused = true
    }
    @State private var dictation = DictationService()
    /// Where dictated words go in the message box while listening.
    @State private var dictationDraft: DictationDraft?
    /// The draft dictation started in; words never land in another conversation's draft.
    @State private var dictationScope: String?
    @AppStorage(WorkspaceStyleKey.motion) private var motionSetting = WorkspaceMotion.full.rawValue
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var motionReduced: Bool { systemReduceMotion || motionSetting == WorkspaceMotion.reduced.rawValue }
    @State private var showMemory = false
    @State private var showSupportingFacts = false
    @State private var inspectingContext:PAContextCapture?
    @State private var showProfileSetup = false
    @State private var showBriefing = false
    @State private var visibleTurnLimit=40
    @State private var transcriptCache=AssistantTranscriptProjectionCache()
    @State private var transcriptScroll=AssistantTranscriptScrollState()
    @State private var transcriptUserScrolling=false
    @State private var sourceDiscovery:PADiscovery?
    @ViewBuilder private func discoveryActions(_ record: PADiscovery, compact: Bool = false, showsActionEntry:Bool = true) -> some View {
        if compact {
            HStack { if showsActionEntry {reviewDiscoveryButtons(record)} }
            HStack { discoverySourceButtons(record) }
        } else {
            HStack { if showsActionEntry {reviewDiscoveryButtons(record)}; discoverySourceButtons(record) }
        }
    }
    private func discoveryClaim(_ record: PADiscovery) -> NativeCreationClaim? {
        guard let id = UUID(uuidString:record.id) else { return nil }
        return model.nativeCreations.state.claims[record.registration + ":" + id.uuidString]
    }
    @ViewBuilder private func reviewDiscoveryButtons(_ record: PADiscovery) -> some View {
        let source=model.reviewSource(record)
        let current=model.reviewRecords(source)
        let related=current.isEmpty ? [record] : current
        let completed=model.reviewCompletedActions(source)
        let saved=Set(model.reviewWork.jobs(record.registration).filter{$0.source.key == source.key}.flatMap{$0.actions.filter{$0.phase == .saved}.map(\.id)})
        let pending=related.contains{ProactiveReviewRules.hasSuggestedAction($0) && !model.reviewDiscoveryCompleted($0) && $0.reviewState != "approved" && !saved.contains($0.id)}
        if completed > 0 {
            Label("\(completed) action\(completed == 1 ? "" : "s") completed",systemImage:"checkmark.circle.fill").font(.caption).foregroundStyle(.secondary)
            Button("View actions") {model.openReviewConversation(related)}
        }
        else if pending {Button("Explore suggested actions") {model.openReviewConversation(related)}}
        if record.reviewState == "pending" || discoveryClaim(record).map({$0.receipt == nil}) == true {Label("Save needs checking",systemImage:"exclamationmark.circle").font(.caption).foregroundStyle(.orange)}
    }
    private func lastDiscoveryEntries(_ turns:[AssistantTranscriptRow])->[String:UUID] {
        let records=Dictionary(model.proactive.state.records.filter{$0.registration == model.inference.activeID}.map{($0.deliveryID,$0)},uniquingKeysWith:{first,_ in first})
        var last:[String:UUID]=[:]
        for row in turns {
            let turn=row.turn
            if let delivery=turn.deliveryID,let record=records[delivery],record.kind != "update" {last[model.reviewSource(record).key]=turn.id}
        }
        return last
    }
    @ViewBuilder private func discoverySourceButtons(_ record: PADiscovery) -> some View {
        Button(record.sourceKind == "whatsapp" ? "Source message" : "Source email") { if record.sourceKind == "whatsapp" { sourceDiscovery=record } else if let message = model.emailSummaries.highlights(model).first(where:{ $0.0.id == record.mailID })?.0 { model.select(message) } }
        Button("Dismiss") { model.proactive.dismiss(record,model:model) }
    }
    private func inspectContext(_ turn:AssistantTurn) {
        guard var capture=turn.contextCapture else {return}
        if capture.preparationNotes == nil {capture.preparationNotes=(turn.toolErrors ?? []).filter(PAReadPrerequisite.legacyPreparation)}
        inspectingContext=capture
    }
    private func copyMessage(_ turn:AssistantTurn) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(turn.content,forType:.string) }
    @ViewBuilder private var historicalDraft: some View {
        let key = displayedSessionID ?? selectedID
        let text = assistant.drafts.text(registration:model.inference.activeID,widget:imageDraftWidget,conversation:key)
        let images = assistant.drafts.images(registration:model.inference.activeID,widget:imageDraftWidget,conversation:key)
        let documents = assistant.drafts.documents(registration:model.inference.activeID,widget:imageDraftWidget,conversation:key)
        if !text.isEmpty || !images.isEmpty || !documents.isEmpty {
            DisclosureGroup("Unsent draft") {
                ScrollView {
                    VStack(alignment:.leading,spacing:8) {
                        if !text.isEmpty { Text(text).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
                        ForEach(images) { image in PAImagePreview(image:image,store:assistant.images,registration:model.inference.activeID,compact:true) }
                        ForEach(documents) { document in PADocumentChip(document:document) }
                    }
                }.frame(maxHeight:140)
            }.font(.caption)
        }
    }
    /// A single line of the message field plus its padding.
    private let composerRow: CGFloat = 34
    private var composerMic: some View {
        DictationButton(dictation:dictation,toggle:toggleDictation).frame(height:composerRow)
            .disabled(widgetID != nil && !assistant.drafts.writable)
            .matchedGeometryEffect(id:"composer-mic",in:composerSpace)
    }
    private var composerSend: some View {
        let stopping = sendingHere && composerEmpty
        return Button { if stopping { assistant.cancel() } else { sendFromButton() } } label: {
            Image(systemName:stopping ? "stop.fill" : "arrow.up").font(.system(size:13,weight:.bold))
                .frame(width:30,height:30).foregroundStyle(palette[.widget]).background(palette[.accent],in:Circle())
        }.buttonStyle(.plain).frame(height:composerRow)
            .help(stopping ? "Stop" : assistant.busy ? "Queue this message" : "Send")
            .accessibilityLabel(stopping ? "Stop" : assistant.busy ? "Queue" : "Send")
            .disabled(!sendingHere && ((widgetID != nil && !assistant.drafts.writable) || composerEmpty || (!model.inference.inferenceVerified || (!assistant.busy && model.inference.foregroundBusy) || model.inference.usagePaused)))
            .matchedGeometryEffect(id:"composer-send",in:composerSpace)
    }
    @Environment(\.widgetLayout) private var layout
    /// Two-row sizes keep the message box and show the latest reply above it, as much as fits.
    private func latestReply(_ turn: AssistantTurn?) -> some View {
        let replying = turn.map { assistant.busy && assistant.requestConversationID == selectedID && assistant.requestTurnID == $0.id } ?? false
        return GeometryReader { geometry in
            Group {
                if let turn, !turn.content.isEmpty {
                    let text = PAProse.display(turn.content)
                    Text((try? AttributedString(markdown:text,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
                        .font(.callout).lineSpacing(2).lineLimit(max(1,Int((geometry.size.height+2)/19))).textSelection(.enabled)
                } else if replying {
                    if assistant.toolStatus.isEmpty { TypingDots() } else { Text(assistant.toolStatus).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                } else {
                    Text("Ask about your day, an email or what needs doing.").font(.callout).foregroundStyle(.secondary)
                }
            }.frame(maxWidth:.infinity,alignment:.topLeading)
        }
    }
    private var composerScope: String { ChatDraftRules.key(registration:model.inference.activeID,widget:imageDraftWidget,conversation:draftKey) }
    /// One click starts on-device dictation straight into the message box and it keeps listening
    /// through pauses; the next click (or Return) stops it and keeps the words. Nothing is sent.
    private func toggleDictation() {
        if dictation.preparing { cancelDictation(); return }
        if dictation.recording { Task { await dictation.stop() }; return }
        guard !dictation.finishing else { return }
        dictationDraft = DictationDraft(draft:draft.wrappedValue)
        dictationScope = composerScope
        dictation.onText = { text, final in dictated(text, final:final) }
        composerFocused = true
        Task { await dictation.start() }
    }
    private func dictated(_ text: String, final: Bool) {
        guard var state = dictationDraft, dictationScope == composerScope, assistant.drafts.writable else { return }
        state.adopt(draft.wrappedValue)
        let value = state.receive(text, final:final)
        dictationDraft = state
        draft.wrappedValue = value
    }
    /// Escape puts the draft back as it was before dictation.
    private func cancelDictation() {
        dictation.cancel()
        if let state = dictationDraft, dictationScope == composerScope { draft.wrappedValue = state.original }
        dictationDraft = nil
    }
    /// Return while listening stops listening and keeps the words; the next Return sends.
    private func submitFromKeyboard() {
        if dictation.recording || dictation.preparing { toggleDictation(); return }
        guard !dictation.finishing else { return }
        send()
    }
    /// The send button while listening stops, waits briefly for the last words, then sends.
    private func sendFromButton() {
        guard dictation.active else { send(); return }
        Task {
            if dictation.preparing { dictation.cancel() } else { await dictation.stop() }
            send()
        }
    }
    var body: some View {
        let conversation=assistant.feed
        let page=transcriptCache.value(owner:assistant,revision:assistant.transcriptRevision,registration:model.inference.activeID,feed:conversation,topic:topic,activeTurnID:assistant.requestTurnID,limit:visibleTurnLimit,sessionID:displayedSessionID,filterSession:true,visible:turnVisible)
        let displayedTurns=quickAsk.map { quick in page.rows.filter { QuickAskRules.shows(created:$0.turn.created,since:quick.since) } } ?? page.rows
        let discoveryEntries=lastDiscoveryEntries(displayedTurns)
        VStack(spacing: 8) {
            // Focus narrows what the PA looks at, so it stays in sight while it is on.
            if quickAsk == nil,!layout.compact,!focusBinding.wrappedValue.isEmpty {
                Label("Focus: " + LifeFocusRules.label(focusBinding.wrappedValue),systemImage:"scope").font(.caption2.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .help("Change the focus in the right-click menu.").accessibilityLabel("Chat focus: " + LifeFocusRules.label(focusBinding.wrappedValue))
            }
            if viewingHistory {
                HStack {
                    Label("Earlier chat",systemImage:"clock.arrow.circlepath").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if assistant.busy && assistant.requestConversationID == selectedID && assistant.requestChatSessionID == displayedSessionID {
                        Button("Stop") { assistant.cancel() }.controlSize(.small)
                    }
                    Button("Return to current chat") { historySelection = nil;composerFocused = true }.controlSize(.small)
                        .accessibilityIdentifier("pa-return-current-chat")
                }
            }
            if quickAsk != nil && displayedTurns.isEmpty { EmptyView() } else if layout.short { latestReply(displayedTurns.last(where:{ $0.turn.role == "assistant" })?.turn) } else {
            ScrollViewReader { proxy in
                ScrollView {
                    TranscriptStack(lazy: quickAsk == nil) {
                        if page.threadCount == 0 && !viewingHistory && quickAsk == nil {
                            VStack(alignment:.leading,spacing:12) {
                                Text("A little clarity for your day").font(.headline)
                                Text("Ask about what's coming up, find an email, or tell me what needs doing.").font(.callout).foregroundStyle(.secondary)
                                VStack(alignment:.leading,spacing:6) {
                                    ForEach(["What should I focus on today?","What's coming up this week?"],id:\.self) { suggestion in
                                        Button(suggestion) { draft.wrappedValue = suggestion }.controlSize(.small)
                                    }
                                }
                            }.padding(.vertical,12)
                        }
                        if quickAsk == nil, page.totalCount > visibleTurnLimit { Button("Earlier conversation (\(page.totalCount-visibleTurnLimit) messages)") { transcriptScroll.pause();visibleTurnLimit+=40 }.font(.caption).frame(maxWidth:.infinity) }
                        if quickAsk == nil, visibleTurnLimit > 40 { Button("Collapse older conversation") { visibleTurnLimit=40;transcriptScroll.reset();if let id=page.lastVisibleTurn?.id {proxy.scrollTo(id,anchor:.bottom)} }.font(.caption).frame(maxWidth:.infinity) }
                        ForEach(displayedTurns) { row in
                            let turn=row.turn
                            if quickAsk == nil, let separator=row.separator { Text(separator).font(.caption.weight(.medium)).foregroundStyle(.secondary).frame(maxWidth:.infinity).padding(.vertical,6) }
                            let replyingHere = turn.role == "assistant" && assistant.busy && assistant.requestConversationID == selectedID && assistant.requestTurnID == turn.id
                            AssistantTranscriptRowContent(key:.init(turn:turn,registration:model.inference.activeID,conversationID:selectedID,topicID:selectedTopicID,lastTurnID:page.lastThreadTurnID,replying:replyingHere,toolStatus:replyingHere ? assistant.toolStatus : "",discoveryEntries:discoveryEntries),colors:palette.colors) {
                            HStack(alignment:.top) {
                            if turn.role == "user" { Spacer(minLength:35) }
                            VStack(alignment: turn.role == "user" ? .trailing : .leading, spacing: 3) {
                            VStack(alignment: .leading, spacing: 5) {
                                if let images=turn.images { ForEach(images) { image in PAImagePreview(image:image,store:assistant.images,registration:model.inference.activeID) } }
                                if let documents=turn.documents { ForEach(documents) { document in PADocumentChip(document:document) } }
                                if turn.content.isEmpty && (turn.images ?? []).isEmpty && (turn.documents ?? []).isEmpty {
                                    if replyingHere && assistant.toolStatus.isEmpty { TypingDots() }
                                    else { Text(replyingHere ? assistant.toolStatus : "This request didn't complete.").foregroundStyle(.secondary) }
                                } else if turn.role == "assistant", turn.deliveryID?.hasPrefix("learned:") == true {
                                    HStack {
                                        Label("Provisional memory",systemImage:"brain").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                        Spacer()
                                        Button("Review supporting facts") { showSupportingFacts = true }.controlSize(.small)
                                    }
                                    Text(PAProse.display(turn.content.components(separatedBy:"\n\n").first ?? turn.content)).lineLimit(3).textSelection(.enabled)
                                    DisclosureGroup("Details") { Text(PAProse.display(turn.content)).textSelection(.enabled) }.font(.caption)
                                } else if turn.role == "assistant" {
                                    AssistantReplyText(content:turn.content,completed:turn.completed,errors:turn.toolErrors).equatable().id(turn.completed)
                                    if let selectedID {AssistantActionApprovalView(model:model,conversationID:selectedID,turn:turn)}
                                    AssistantLearnedRuleView(model:model,turn:turn)
                                } else if !turn.content.isEmpty { Text(turn.content).textSelection(.enabled) }
                                if !viewingHistory, turn.completed, turn.role == "assistant",turn.id == page.lastThreadTurnID,let choices=turn.choices {
                                    ViewThatFits(in:.horizontal) {
                                        HStack { ForEach(choices,id:\.self) { choice in Button(choice) { draft.wrappedValue=choice; send() }.disabled(assistant.busy || model.inference.foregroundBusy || model.inference.usagePaused) } }
                                        VStack(alignment:.leading) { ForEach(choices,id:\.self) { choice in Button(choice) { draft.wrappedValue=choice; send() }.disabled(assistant.busy || model.inference.foregroundBusy || model.inference.usagePaused) } }
                                    }.controlSize(.small)
                                }
                                if let notes=turn.memoryNotes,!notes.isEmpty {
                                    DisclosureGroup("Memory tool notes") { ForEach(Array(notes.enumerated()),id:\.offset) { _,note in Text(note).font(.caption).foregroundStyle(.orange).textSelection(.enabled) } }
                                        .font(.caption)
                                }
                                if turn.role == "assistant",turn.completed,case let errors = PAReadPrerequisite.visibleFailures(unresolved:turn.unresolvedToolErrors,history:turn.toolErrors),!errors.isEmpty {
                                    DisclosureGroup("What went wrong") { ForEach(Array(errors.enumerated()),id:\.offset) { _,reason in Text(reason).font(.caption).textSelection(.enabled) } }.font(.caption)
                                }
                                if turn.role == "assistant", assistant.mailSearchTurnID == turn.id,
                                   assistant.mailSearchConversationID == selectedID, assistant.mailSearchTopicID == selectedTopicID,
                                   let lookup = assistant.visibleMailLookup, !lookup.status.isEmpty {
                                    DisclosureGroup("Mail search details") {
                                        VStack(alignment:.leading,spacing:6) {
                                            Text(lookup.status).foregroundStyle(.secondary).textSelection(.enabled)
                                            if !lookup.results.isEmpty {
                                                Menu("Mail sources") { ForEach(lookup.results) { message in Button(message.account + " · " + message.subject) { model.select(message) } } }
                                            }
                                            if !viewingHistory && lookup.hasUnavailable { Button("Retry unavailable reads") { draft.wrappedValue = "Retry unavailable mail reads."; send() }.disabled(assistant.busy || model.inference.foregroundBusy || model.inference.usagePaused) }
                                            if !viewingHistory && lookup.hasMore { Button("Continue mail search") { draft.wrappedValue = "Continue the email search."; send() }.disabled(assistant.busy || model.inference.foregroundBusy || model.inference.usagePaused) }
                                        }.controlSize(.small)
                                    }.font(.caption).accessibilityIdentifier("pa-mail-search-details")
                                }
                                if replyingHere && !turn.content.isEmpty {
                                    if assistant.toolStatus.isEmpty { TypingDots() } else { Text(assistant.toolStatus).font(.caption).foregroundStyle(.secondary) }
                                }
                                if turn.deliveryID?.contains(":morning:") == true { Button("Briefing and sources") { showBriefing = true }.controlSize(.small) }
                                if let delivery = turn.deliveryID, let record = model.proactive.record(delivery:delivery,model:model) {
                                    ViewThatFits(in:.horizontal) {
                                    discoveryActions(record,showsActionEntry:discoveryEntries[model.reviewSource(record).key] == turn.id)
                                    VStack(alignment:.leading,spacing:6) { discoveryActions(record,compact:true,showsActionEntry:discoveryEntries[model.reviewSource(record).key] == turn.id) }
                                    }.controlSize(.small)

                                }
                                if turn.role == "assistant" && !turn.completed && assistant.requestTurnID != turn.id && !turn.content.isEmpty { Text("Partial response").font(.caption).foregroundStyle(.orange) }
                            }.font(.callout)
                                .padding(.horizontal,turn.role == "user" ? 13 : 2).padding(.vertical,turn.role == "user" ? 8 : 2)
                                .frame(maxWidth: turn.role == "user" ? nil : .infinity, alignment: .leading)
                                .background(turn.role == "user" ? palette[.userBubble] : .clear,in:UnevenRoundedRectangle(topLeadingRadius:18,bottomLeadingRadius:18,bottomTrailingRadius:6,topTrailingRadius:18,style:.continuous))
                                .accessibilityElement(children:.contain).accessibilityLabel(turn.role == "user" ? "Your message" : "PA message")
                                if let date = turn.created, !replyingHere { TranscriptHoverTime(date:date).padding(.horizontal,turn.role == "user" ? 4 : 2) }
                            }
                                .modifier(TranscriptRowHover())
                            .background(TranscriptMessageMenu(sources:turn.contextCapture == nil ? nil : {inspectContext(turn)},copy:turn.content.isEmpty ? nil : {copyMessage(turn)}))
                            .accessibilityActions {
                                if turn.contextCapture != nil {
                                    Button("Sources & searches") {inspectContext(turn)}
                                }
                                if !turn.content.isEmpty { Button("Copy") {copyMessage(turn)} }
                            }
                            .accessibilityIdentifier("pa-turn-"+turn.id.uuidString)

                            }
                            }.equatable().id(turn.id)
                            .transition(.asymmetric(insertion:.opacity.combined(with:.offset(y:8)),removal:.opacity))
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for:CGFloat.self) { $0.size.height } action: { height in if quickAsk != nil { quickTranscriptHeight = height } }
                    .animation(motionReduced ? nil : .smooth(duration:0.3),value:page.lastVisibleTurn?.id)
                }.onScrollGeometryChange(for:Double.self) { geometry in
                    Double(geometry.contentSize.height-geometry.visibleRect.maxY)
                } action: { _, distance in transcriptScroll.update(distanceFromBottom:distance,userScrolling:transcriptUserScrolling) }
                .onScrollPhaseChange { _, phase in transcriptUserScrolling = phase == .tracking || phase == .interacting || phase == .decelerating }
                .scrollEdgeFade()
                .onChange(of:page.lastVisibleTurn?.content) { if transcriptScroll.followsBottom,let id=page.lastVisibleTurn?.id {proxy.scrollTo(id,anchor:.bottom)} }
                .onChange(of:page.lastVisibleTurn?.id) { if transcriptScroll.followsBottom,let id=page.lastVisibleTurn?.id {proxy.scrollTo(id,anchor:.bottom)} }
                .onChange(of:selectedID) { visibleTurnLimit=40;transcriptScroll.reset();if let id=page.lastVisibleTurn?.id {proxy.scrollTo(id,anchor:.bottom)} }
                .onChange(of:selectedTopicID) { visibleTurnLimit=40;transcriptScroll.reset();if let id=page.lastVisibleTurn?.id {proxy.scrollTo(id,anchor:.bottom)} }
                .onAppear { if let id=page.lastVisibleTurn?.id {proxy.scrollTo(id,anchor:.bottom)} }
            }
            // Another chat (a new one, one that starts after a quiet spell, or history) replaces every
            // row, so it gets a fresh scroll view, as reopening the dashboard gives. Reusing the old one
            // left the transcript blank after a quiet-spell send until the dashboard was reopened (2 November).
            .id(displayedSessionID)
            .frame(height:quickAsk == nil ? nil : QuickAskRules.transcriptHeight(content:quickTranscriptHeight))
            }
            if viewingHistory { historicalDraft }
            if model.memoryLearning.canUndoQuestion(model.inference.activeID) { HStack { Text("Question dismissed").font(.caption).foregroundStyle(.secondary); Button("Undo") { model.memoryLearning.undoQuestion(model.inference.activeID) }.controlSize(.small); Spacer() } }
            if let error = assistant.error, errorHere, !model.inference.usagePaused { DisclosureGroup("Request didn’t complete") { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }.font(.caption) }
            if model.inference.usagePaused {
                HStack {
                    Text("Subscription access was rejected; saved sources remain available.").font(.caption).foregroundStyle(.secondary)
                    Button("Check access") { model.checkProviderAccess() }.disabled(model.inference.busy || assistant.busy)
                    Button("Usage") { NSWorkspace.shared.open(model.inference.provider.usageURL) }
                }
                DisclosureGroup("Access details") { Text(model.providerAccessMessage).font(.caption).foregroundStyle(.orange) }.font(.caption)
            }
            if !viewingHistory, quickAsk == nil { AssistantBackgroundStatus(model:model,assistant:assistant) }
            let queued=assistant.queue.items.filter { $0.registration == model.inference.activeID && $0.topicID == selectedTopicID && $0.chatSessionID == displayedSessionID && $0.state != .completed }
            if !queued.isEmpty {
                DisclosureGroup("Queued requests (\(queued.count))") {
                    ForEach(queued) { item in
                        HStack(alignment:.top) {
                            VStack(alignment:.leading) { Text(item.prompt.isEmpty ? (item.images ?? []).isEmpty ? "Attached document" : "Attached image" : item.prompt).lineLimit(2);if let images=item.images,!images.isEmpty { Text("\(images.count) attached image(s)").font(.caption) };if let documents=item.documents,!documents.isEmpty { Text("\(documents.count) attached document(s)").font(.caption) }; Text(item.state == .interrupted ? "Interrupted — check the transcript before submitting again" : item.state == .running ? "Working…" : item.state == .needsAnswer ? "Waiting for your answer in chat" : "Waiting").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            if item.state != .running { Button { assistant.discardQueued(item.id) } label:{ Image(systemName:"xmark") }.buttonStyle(.plain).help("Remove queued request") }
                        }
                    }
                    Button("Continue waiting requests") { assistant.resumeQueue(model:model) }.disabled(assistant.busy || model.inference.foregroundBusy || model.inference.usagePaused)
                }.font(.caption)
            }
            if !viewingHistory {
            if let queueError=assistant.queue.error { Text(queueError).font(.caption).foregroundStyle(.orange) }
            if let error = assistant.drafts.error, widgetID != nil { Text(error).font(.caption).foregroundStyle(.orange) }
            if let imageError { Text(imageError).font(.caption).foregroundStyle(.orange) }
            if !attachedDocuments.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing:6) { ForEach(attachedDocuments) { document in PADocumentChip(document:document) { removeDocument(document) } } }
                }.scrollIndicators(.never)
            }
            if !attachedImages.isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment:.top,spacing:10) {
                        ForEach(attachedImages) { image in
                            VStack(spacing:3) {
                                PAImagePreview(image:image,store:assistant.images,registration:model.inference.activeID,compact:true)
                                Button { removeImage(image) } label:{ Label("Remove",systemImage:"xmark") }.font(.caption).buttonStyle(.plain).accessibilityLabel("Remove attached image")
                            }
                        }
                    }
                }.frame(height:88)
            }
            // One line: mic, text and send share a pill. Once the text wraps, the text takes the full
            // width and mic and send move to a row underneath, until the box is empty again.
            // The editor keeps its place in the tree either way, so focus and Undo survive the change.
            VStack(alignment:.leading,spacing:0) {
            HStack(alignment:.bottom,spacing:6) {
                // Mic and send share the single-line field's height, so they sit centred on the text.
                if !composerExpanded { composerMic }
                ZStack(alignment:.topLeading) {
                    if draft.wrappedValue.isEmpty { Text(dictation.recording ? "Listening…" : dictation.preparing ? "Starting dictation…" : PAIdentity.placeholder(assistant.displayName)).foregroundStyle(.secondary).lineLimit(1).padding(.top,2).allowsHitTesting(false) }
                    PAChatComposer(text:draft,focused:Binding(get:{composerFocused},set:{composerFocused=$0}),height:$composerHeight,scope:composerScope,enabled:assistant.drafts.writable,textColor:NSColor(palette[.text]),pasteImage:pasteImage,dropFiles:dropFiles,submit:submitFromKeyboard,cancel:{ if dictation.active { cancelDictation(); return true }; if let quickAsk { quickAsk.dismiss(); return true }; return false })
                        .frame(height:composerHeight)
                }.padding(.top,composerExpanded ? 10 : 6).padding(.bottom,composerExpanded ? 0 : 6).padding(.horizontal,composerExpanded ? 8 : 0)
                if !composerExpanded { composerSend }
            }
            if composerExpanded {
                HStack(spacing:6) { composerMic; Spacer(minLength:0); composerSend }
            }
            }
            .padding(.horizontal,6).padding(.vertical,4)
            .animation(motionReduced ? nil : .smooth(duration:0.22), value:composerExpanded)
            // The shadow belongs to the box's background, so typing and the caret don't redraw it.
            .background { RoundedRectangle(cornerRadius:composerExpanded ? 18 : 21,style:.continuous).fill(palette[.input]).shadow(color:.black.opacity(0.06),radius:8,y:3) }
            .overlay(RoundedRectangle(cornerRadius:composerExpanded ? 18 : 21,style:.continuous).strokeBorder(palette[.text].opacity(composerFocused ? 0.18 : 0.1)))
            .onChange(of:composerHeight) { _,height in if height > Self.singleLineLimit && !composerExpanded { composerExpanded = true } }
            .onChange(of:draft.wrappedValue.isEmpty) { _,empty in if empty { composerExpanded = false } }
            .onChange(of:composerScope) { composerExpanded = composerHeight > Self.singleLineLimit && !draft.wrappedValue.isEmpty }
            if let note = dictation.note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
            if errorHere && assistant.error?.contains("Choose the specific target") == true {
                Picker("Specific action target", selection: $model.assistantActions.selectedTarget) {
                    Text("Choose an item").tag("")
                    ForEach(model.assistantActions.targets) { Text($0.label).tag($0.id) }
                }
            }
            }
        }.onAppear {
            if selectedID == nil { assistant.openPA() }
            showDraft()
            // The pill opens to type into straight away.
            if quickAsk != nil { composerFocused = true }
        }.task(id:model.assistantFocusRequest?.id) {
            guard let request = model.assistantFocusRequest, request.widgetID == widgetID else { return }
            // Navigation first mounts the selected widget and its saved draft.
            historySelection = nil
            await Task.yield()
            guard !Task.isCancelled, model.assistantFocusRequest == request else { return }
            composerFocused = true
            model.assistantFocusRequest = nil
        }.onDisappear { if dictation.active { dictation.cancel() }; assistant.drafts.hide(widget:imageDraftWidget); assistant.drafts.flush() }
        .onChange(of:selectedID) { historySelection=nil;showHistory=false;historyEntries=[];showDraft() }
        .onChange(of:selectedTopicID) { showProfileSetup=false; showDraft() }
        .onChange(of:currentSessionID) { showDraft() }
        .onChange(of:displayedSessionID) { visibleTurnLimit=40;transcriptScroll.reset() }
        .onChange(of:model.inference.activeID) { assistant.drafts.flush(); assistant.openPA(); historySelection=nil;historyEntries=[];showHistory=false;showMemory = false; showSupportingFacts = false; inspectingContext=nil;showProfileSetup=false;sourceDiscovery=nil; showDraft() }
        .onChange(of:sourceDiscovery.map{model.proactive.visible($0,model:model)}) { _,available in if available == false {sourceDiscovery=nil} }
        .onChange(of:model.inference.usagePaused) { _, paused in
            if !paused, let error = assistant.error, PAProvider.isUsageLimitError(error) { assistant.error = nil }
        }.sheet(isPresented:$showRename) { PANameEditor(assistant:assistant) }.sheet(isPresented:$showBriefing) { ScrollView { BriefingView(model:model,briefings:model.briefings) }.padding(20).frame(width:650,height:600) }.sheet(isPresented:$showMemory) { ContextPagesView(model:model,registration:model.inference.activeID) }.sheet(isPresented:$showSupportingFacts) { PAMemoryView(memory:assistant.memory,registration:model.inference.activeID,conversationID:selectedTopicID,topicTitle:topic?.title,learning:model.memoryLearning,assistant:assistant,checkContext:{ model.memoryLearning.check(model,manual:true) },organisation:model.lifeOrganisation,organiseContext:{ model.lifeOrganisation.check(model,manual:true,topic:selectedTopicID) },model:model,focusAreas:focusAreas) }.sheet(item:$inspectingContext) { capture in PAContextCaptureView(capture:capture,model:model,registration:model.inference.activeID) }.sheet(item:$sourceDiscovery) { record in DiscoveryEvidenceView(record:record,model:model) }.sheet(isPresented:$showProfileSetup) {
            PAProfileSetupPanel(model:model,assistant:assistant,topicID:selectedTopicID,registration:model.inference.activeID)
        }.onChange(of:composerScope) { if dictation.active { dictation.cancel() } }
        .sheet(isPresented:$showHistory) {
            AssistantChatHistoryView(entries:historyEntries,select:{ entry in historySelection = .init(sessionID:entry.sessionID);showHistory=false },close:{showHistory=false})
        }.padding(quickAsk == nil ? 16 : 6)
        // The whole chat tile takes dropped files; a quiet outline shows only while a drag is over it.
        .contentShape(Rectangle())
        .onDrop(of:ChatDropIntake.acceptedTypes,isTargeted:$dropTargeted) { providers in
            guard acceptsDrops else { return false }
            dropFiles(.providers(providers));return true
        }
        .overlay { if dropTargeted && acceptsDrops { RoundedRectangle(cornerRadius:18,style:.continuous).strokeBorder(palette[.accent].opacity(0.45),lineWidth:2).background(palette[.accent].opacity(0.04),in:RoundedRectangle(cornerRadius:18,style:.continuous)).padding(4).allowsHitTesting(false).accessibilityHidden(true) } }
        .widgetMenu(assistant.displayName,status:heartbeatStatus) { chatMenuItems }
    }
    private var heartbeatStatus: String? {
        model.heartbeat.state.accounts[model.inference.activeID]?.assessed.map { "heartbeat " + $0.formatted(date:Calendar.current.isDateInToday($0) ? .omitted : .abbreviated,time:.shortened) }
    }
    /// The right-click menu; a message keeps its own Sources & searches and Copy.
    @ViewBuilder private var chatMenuItems: some View {
        Button("New chat",systemImage:"square.and.pencil") { startNewChat() }
            .disabled(assistant.busy || model.inference.foregroundBusy || assistant.setupActive(selectedTopicID))
        Button("Chat history…",systemImage:"clock.arrow.circlepath") {
            historyEntries = AssistantChatHistoryEntry.entries(assistant.feed)
            showHistory = true
        }
        Menu("Focus: " + LifeFocusRules.label(focusBinding.wrappedValue),systemImage:"scope") {
            Button("All areas") { focusBinding.wrappedValue = [] }
            Divider()
            ForEach(LifeArea.allCases.filter{$0 != .unsorted}) { area in
                Toggle(area.title,isOn:Binding(get:{focusBinding.wrappedValue.contains(area)},set:{ enabled in
                    let values=enabled ? focusBinding.wrappedValue+[area] : focusBinding.wrappedValue.filter{$0 != area}
                    focusBinding.wrappedValue=LifeFocusRules.normalised(values.map(\.rawValue))
                }))
            }
        }
        if supportsReadingMode { Button(readingMode ? "Compact chat" : "Expand chat") { readingMode.toggle() } }
        Divider()
        Button("Name your PA…") { showRename = true }.disabled(assistant.busy)
        Button("Context…") { showMemory = true }
        Button(assistant.setupActive(selectedTopicID) ? "Continue context setup…" : "Set up my PA…") { showProfileSetup=true }.disabled(assistant.busy)
        Text(assistant.contextEnabled ? "Apple source context enabled" : "Apple source context off")
    }
}
struct AssistantSourceSettings: View {
    /// The Settings pages this view fills (16 November tidy).
    enum Page { case chat, heartbeat, learning, sources }
    @Bindable var model: DashboardModel
    @Bindable var assistant: AssistantService
    @Environment(\.openWindow) private var openWindow
    var page: Page = .chat
    /// Settings shows the instructions in Memory → What 3PO knows.
    var showAssistantInstructions: () -> Void = {}
    @State private var showingActivity=false
    var body: some View {
        Group {
            switch page {
            case .chat:
                Section("Assistant") {
                    LabeledContent("Name") {
                        HStack(spacing:10) { Text(assistant.displayName); PANameSetting(assistant:assistant,title:"Rename…") }
                    }
                    LabeledContent("Instructions") {
                        Button("Open Assistant instructions") { showAssistantInstructions() }
                            .disabled(model.inference.activeID.isEmpty)
                    }
                    Text("How your assistant should talk and work. They sit in Memory with your other instructions.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Looking things up") {
                    Toggle("Use source context in assistant replies", isOn: $assistant.contextEnabled)
                    Text("When on, the assistant can look up relevant Calendar events, Reminders, email and separately enabled WhatsApp context when needed. Replies begin with the current chat, your instructions and a small guide to available context. Choose which calendars, lists and accounts in Sources.").font(.caption).foregroundStyle(.secondary)
                }
            case .sources:
                Section("Calendar, Reminders and Mail") {
                    sourceMenu("Calendars", sources: model.calendarData.sources, excluded: $assistant.excludedCalendars)
                    sourceMenu("Reminder lists", sources: model.reminderData.sources, excluded: $assistant.excludedLists)
                    sourceMenu("Mail accounts", sources: model.mailData.accounts.map { SourceOption(id: $0.id, title: $0.title, account: "", writable: false) }, excluded: $assistant.excludedAccounts)
                    Text("Read from the Apple apps on this Mac. Untick a calendar, list or account to keep it out of chat, heartbeat checks and Today’s brief. Reminders stays the source of truth for to-dos and shopping; Mail is read-only. Refreshing collects changes locally and makes no AI calls.").font(.caption).foregroundStyle(.secondary)
                    Text("Calendar status: " + model.paOrientationHealth.detail).font(.caption).foregroundStyle(.secondary)
                    if let orientation = model.paOrientation {
                        Text(orientation.coverage(enabledCount:orientation.calendar.events.filter { !assistant.excludedCalendars.contains($0.calendarID) }.count)).font(.caption).foregroundStyle(.secondary)
                    }
                    LabeledContent("macOS access") {
                        Button("Open Privacy & Security") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security")!) }
                    }
                }
            case .heartbeat:
                Section("Automatic checks") {
                    Toggle("Check on things automatically",isOn:$model.heartbeat.enabled)
                    Picker("Check every",selection:$model.heartbeat.intervalMinutes) { Text("15 minutes").tag(15);Text("30 minutes").tag(30);Text("1 hour").tag(60);Text("2 hours").tag(120) }
                    Toggle("Include email assessment",isOn:$model.emailSummaries.enabled)
                    Toggle("Include selected WhatsApp chats",isOn:$model.heartbeat.whatsappEnabled)
                    Text("New mail and messages are reviewed within about 20 minutes of arriving; nothing is re-read when nothing is new. The full check, including memory learning, runs at the interval above. Times missed while the Mac was asleep catch up once.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Review inbox") {
                    Toggle("Prepare review items",isOn:$model.proactive.enabled)
                    Text(model.proactive.status(model)).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Open Review inbox") {model.workspace.showReviewInbox();openWindow(id:"dashboard")}.disabled(model.workspace.readOnly)
                        Button("Check suggestions once") { model.proactive.check(model,manual:true) }.disabled(model.inference.busy || model.proactive.busy || model.inference.usagePaused)
                        if model.proactive.canUndo { Button("Undo dismissed suggestion") { model.proactive.undo(model) } }
                    }
                }
                Section("Today’s brief") {
                    BriefRefreshTimesRows(times:$model.briefings.refreshTimes)
                    Text("Today’s brief is rewritten at these times, and whenever you choose Update.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Recent heartbeats") {
                    let progress=model.heartbeat.state.accounts[model.inference.activeID]
                    LabeledContent("Last source check",value:progress?.checked?.formatted(date:.abbreviated,time:.shortened) ?? "Not recorded")
                    LabeledContent("Last completed heartbeat",value:progress?.assessed?.formatted(date:.abbreviated,time:.shortened) ?? "Not recorded")
                    LabeledContent("Automatic review",value:model.heartbeat.scheduleStatus(model))
                    HStack {
                        Button("View heartbeat history…") {showingActivity=true}
                        Button("Run heartbeat now") { model.heartbeat.check(model,manual:true) }.disabled(model.heartbeat.manualCheckBlockReason(model) != nil).help(model.heartbeat.manualCheckHelp(model))
                    }
                    Text("Heartbeats process submitted feedback, analyse saved sources, learn and organise useful context, suggest actions and update Today’s brief. A failed stage keeps completed work and tries fresh information next time. Your queued requests use Continue queue.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Daily AI call limit") {
                    Picker("Daily limit",selection:$model.heartbeat.dailyCallLimit) { Text("Off").tag(0);ForEach([8,16,32,64,96],id:\.self) { Text("\($0) calls").tag($0) } }
                    Text(model.heartbeat.budgetStatus(model.inference.activeID)).font(.caption).foregroundStyle(.secondary)
                    Text("Off by default. Optionally limit daily heartbeat AI calls, including email review, memory learning, suggestions and brief updates. One heartbeat can use several calls. Your AI provider's plan limits still apply.").font(.caption).foregroundStyle(.secondary)
                }
            case .learning:
                Section("Saved context") {
                    Toggle("Use saved context in PA replies",isOn:Binding(get:{assistant.memory.enabled},set:{assistant.memory.enabled=$0}))
                    Toggle("Allow context learning and maintenance",isOn:Binding(get:{assistant.memory.learningEnabled},set:{assistant.memory.learningEnabled=$0})).disabled(!assistant.memory.enabled)
                    Text("Human memories keep their evidence and correction history. Imported messages are attributed to their source and remain provisional. Forgetting a saved memory prevents the same evidence from being learned again.").font(.caption).foregroundStyle(.secondary)
                }
                Section("WhatsApp context learning") {
                    Text(model.sourceLearning.status(model)).font(.caption).foregroundStyle(.secondary)
                    Text("Selected chats allowed for review may also teach useful context. Receiving messages alone never learns. Manage selected chats in Sources → WhatsApp → PA chat access.").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Review recent WhatsApp context") { model.sourceLearning.check(model,manual:true) }.disabled(model.inference.busy || model.sourceLearning.busy || model.inference.usagePaused || model.learningRuntime().whatsappLearningAccess.learnContext != true)
                        if model.sourceLearning.busy { Button("Stop learning") { model.sourceLearning.cancel() } }
                    }
                    if let error=model.sourceLearning.error { Text(error).font(.caption).foregroundStyle(.orange) }
                }
                Section("Source memory") {
                    Text("Sources allowed for review can also teach memory during a heartbeat. Refresh only collects data. Newly included sources baseline existing content; Review once can assess a small existing batch. Facts retain exact evidence and remain editable. Turn off Allow context learning and maintenance above to pause learning.").font(.caption).foregroundStyle(.secondary)
                    ForEach(NativeLearningRules.kinds,id:\.rawValue) { kind in
                        VStack(alignment:.leading,spacing:6) {
                            if model.learningRuntime().permitsReviewLearning(kind) {
                                Label(NativeSourceLearningService.title(kind)+" · included through review access",systemImage:"checkmark.circle")
                            } else {
                                Toggle("Learn from " + NativeSourceLearningService.title(kind),isOn:Binding(get:{model.nativeSourceLearning.enabled(kind,registration:model.inference.activeID)},set:{model.nativeSourceLearning.setEnabled($0,kind:kind,model:model)}))
                            }
                            Text(model.nativeSourceLearning.status(kind,model:model)).font(.caption).foregroundStyle(.secondary)
                            Text(NativeSourceLearningService.coverage(kind)).font(.caption).foregroundStyle(.secondary)
                            Button("Review " + NativeSourceLearningService.title(kind) + " once") { model.nativeSourceLearning.check(model,kind:kind,manual:true) }
                                .disabled(!model.nativeSourceLearning.permittedKind(kind,model:model.learningRuntime()) || !assistant.memory.enabled || !assistant.memory.learningEnabled || !assistant.contextEnabled || model.inference.busy || model.nativeSourceLearning.busy || model.sourceLearning.busy || model.inference.usagePaused)
                        }
                    }
                    Text("At most 8 items and 4 facts per pass. Conversation, source learning and organisation share 4 automatic passes/day with a 30-minute gap. Review once is an explicit extra assessment, not a permission to edit Apple apps.").font(.caption).foregroundStyle(.secondary)
                    if model.nativeSourceLearning.busy { Button("Stop source learning") { model.nativeSourceLearning.cancel() } }
                    if let error=model.nativeSourceLearning.error { Text(error).font(.caption).foregroundStyle(.orange) }
                }
            }
        }.sheet(isPresented:$showingActivity) {BackgroundActivityView(model:model)}
    }
    /// A row naming how many are used ("All 4", "3 of 4"); the menu ticks each one.
    private func sourceMenu(_ title: String, sources: [SourceOption], excluded: Binding<Set<String>>) -> some View {
        let used = sources.filter { !excluded.wrappedValue.contains($0.id) }.count
        return LabeledContent(title) {
            Menu(sources.isEmpty ? "None found" : used == sources.count ? "All \(sources.count)" : "\(used) of \(sources.count)") {
                ForEach(sources) { source in
                    Toggle(source.label, isOn: Binding(get: { !excluded.wrappedValue.contains(source.id) }, set: { enabled in if enabled { excluded.wrappedValue.remove(source.id) } else { excluded.wrappedValue.insert(source.id) } }))
                }
            }
            .fixedSize()
            .disabled(sources.isEmpty)
        }
    }
}

struct BackgroundActivityView:View {
    @Bindable var model:DashboardModel
    @Environment(\.dismiss) private var dismiss
    private var registration:String {model.inference.activeID}
    private var runs:[PAReviewRun] {Array((model.heartbeat.state.accounts[registration]?.reviews ?? []).reversed())}
    private var retrying:Bool {model.heartbeat.state.accounts[registration]?.retryReason == "failure"}
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text("Heartbeat history").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") {dismiss()}.keyboardShortcut(.cancelAction)
            }
            HStack {
                Label(model.heartbeat.scheduleStatus(model),systemImage:"waveform.path.ecg")
                    .font(.callout).foregroundStyle(retrying ? .orange : .secondary)
                Spacer()
                Button("Run now") {model.heartbeat.check(model,manual:true)}
                    .disabled(model.heartbeat.manualCheckBlockReason(model) != nil)
                    .help(model.heartbeat.manualCheckHelp(model))
            }
            if retrying {Text("The last heartbeat did not finish. Saved work is kept; the next check runs automatically.").font(.caption).foregroundStyle(.secondary)}
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    if runs.isEmpty {Text("Heartbeats will appear here as they run.").foregroundStyle(.secondary).padding(.vertical,24)}
                    ForEach(runs) {run in
                        let running=model.heartbeat.reviewInProgress(run,registration:registration)
                        DisclosureGroup {
                            VStack(alignment:.leading,spacing:10) {
                                if let steps=run.steps {
                                    ForEach(steps) {step in
                                        VStack(alignment:.leading,spacing:3) {
                                            HStack {Text(step.title);Spacer();Text(step.status == "running" && !running ? "Interrupted" : step.label).foregroundStyle(step.status == "failed" ? .orange : .secondary)}
                                            if let detail=step.detail {Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)}
                                        }
                                    }
                                }
                                Text(running ? model.heartbeat.statusFor(registration) : run.failure ?? run.detail)
                                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                HStack {
                                    Text("\(run.calls) AI call\(run.calls == 1 ? "" : "s")")
                                    Spacer()
                                    Text(run.manual ? "Run manually" : "Scheduled")
                                    if let finished=run.finished {Text("· \(max(0,Int(finished.timeIntervalSince(run.started))))s")}
                                }.font(.caption).foregroundStyle(.secondary)
                                if run.handled > 0 {Text("\(run.handled) items linked to existing plans or completed reminders").font(.caption).foregroundStyle(.secondary)}
                            }.padding(.top,10)
                        } label: {
                            VStack(alignment:.leading,spacing:5) {
                                HStack {
                                    Text(run.started.formatted(date:.abbreviated,time:.shortened)).font(.callout.weight(.semibold))
                                    Spacer()
                                    Text(run.outcome(running:running)).font(.caption.weight(.medium))
                                        .foregroundStyle(["paused","failed","interrupted"].contains(run.phase) ? .orange : run.briefUpdated == true ? .green : .secondary)
                                }
                                Text(running ? model.heartbeat.statusFor(registration) : run.summary).font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(12).background(Color.primary.opacity(0.04),in:RoundedRectangle(cornerRadius:10))
                    }
                    DisclosureGroup("Source status & usage") {
                        VStack(alignment:.leading,spacing:8) {
                            Text(model.heartbeat.budgetStatus(registration))
                            if let error=model.emailSummaries.error {Text("Email: "+error).foregroundStyle(.orange)}
                            if let error=model.proactive.error {Text("Suggestions: "+error).foregroundStyle(.orange)}
                            if let error=model.mailHealth.error {Text("Mail: "+error).foregroundStyle(.orange)}
                            Text(model.heartbeat.mailReviewStatus(model))
                            Text(model.emailSummaries.coverage(model))
                            Text("Calendar: "+model.paOrientationHealth.detail)
                            Text("Reminders: "+model.reminderHealth.detail)
                            Text("Completion evidence: "+model.completedReminderHealth.detail)
                        }.font(.caption).foregroundStyle(.secondary).textSelection(.enabled).padding(.top,8)
                    }.padding(12)
                    ReviewHistoryView(model:model)
                    Text("Last 20 runs for this account. Opening history uses no AI. 3PO must be open and the Mac awake.").font(.caption).foregroundStyle(.secondary).padding(.horizontal,12)
                }
            }
        }.padding(24).frame(width:650,height:650)
            .onAppear {
                #if DEBUG
                model.heartbeat.seedHistoryPreview(registration,validationDetail:ReviewInboxEvaluation.dateDiagnosticPreview())
                #endif
            }
    }
}

/// The PA is writing: three dots rising in turn. Still with Reduce Motion.
/// The wave plays as Core Animation loops (as the voice bars do), so nothing runs on the main thread
/// for each frame while a reply is awaited; a per-frame timeline redrew the whole tile 60–120 times a second.
struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspacePalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @AppStorage(WorkspaceStyleKey.motion) private var motion = WorkspaceMotion.full.rawValue
    var body: some View {
        let still = reduceMotion || motion == WorkspaceMotion.reduced.rawValue
        Group {
            if still {
                HStack(spacing: TypingDotsLayout.spacing) {
                    ForEach(0..<3, id: \.self) { _ in Circle().frame(width: TypingDotsLayout.size, height: TypingDotsLayout.size).opacity(0.35) }
                }.foregroundStyle(.secondary)
            } else {
                TypingDotsLayers(colour: NSColor(palette[.text]), dark: scheme == .dark)
                    .frame(width: TypingDotsLayout.width, height: TypingDotsLayout.size)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement().accessibilityLabel("Thinking")
    }
}
enum TypingDotsLayout {
    static let size: CGFloat = 6, spacing: CGFloat = 5, rise: CGFloat = 4, period = 1.2
    static var width: CGFloat { size * 3 + spacing * 2 }
    /// 0 at rest, 1 at the top: each dot rises and falls over half the period, then rests, in turn.
    static func wave(_ time: Double, dot: Int) -> Double { max(0, sin(time * 2 * .pi / period - Double(dot) * 0.8)) }
}
private struct TypingDotsLayers: NSViewRepresentable {
    var colour: NSColor
    var dark: Bool
    func makeNSView(context: Context) -> TypingDotsLayerView { TypingDotsLayerView() }
    func updateNSView(_ view: TypingDotsLayerView, context: Context) { view.show(colour: colour, dark: dark) }
}
final class TypingDotsLayerView: NSView {
    private let dots = (0..<3).map { _ in CALayer() }
    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer() // layer-hosting: the dots are ours, AppKit draws nothing here
        wantsLayer = true
        layer?.masksToBounds = false
        dots.forEach { layer?.addSublayer($0) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); place() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { animate() }
    }
    /// The SwiftUI version drew the dots in the secondary text colour.
    func show(colour: NSColor, dark: Bool) {
        var resolved = colour.withAlphaComponent(colour.alphaComponent * 0.5).cgColor
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            resolved = colour.withAlphaComponent(colour.alphaComponent * 0.5).cgColor
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        dots.forEach { $0.backgroundColor = resolved }
        CATransaction.commit()
    }
    private func place() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let size = TypingDotsLayout.size, step = size + TypingDotsLayout.spacing
        let left = (bounds.width - TypingDotsLayout.width) / 2 + size / 2
        for (index, dot) in dots.enumerated() {
            dot.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            dot.cornerRadius = size / 2
            dot.position = CGPoint(x: left + step * CGFloat(index), y: bounds.midY)
        }
        CATransaction.commit()
    }
    private func animate() {
        let period = TypingDotsLayout.period, steps = 72, start = CACurrentMediaTime()
        // Phase from the wall clock, as the timeline had, so a reappearing view doesn't restart the wave.
        let clock = Date.timeIntervalSinceReferenceDate
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (index, dot) in dots.enumerated() {
            let waves = (0...steps).map { TypingDotsLayout.wave(clock + period * Double($0) / Double(steps), dot: index) }
            dot.opacity = Float(0.35 + 0.5 * waves[0])
            let rise = CAKeyframeAnimation(keyPath: "transform.translation.y")
            rise.values = waves.map { Double(TypingDotsLayout.rise) * $0 } // layer space: up is positive
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = waves.map { 0.35 + 0.5 * $0 }
            let loop = CAAnimationGroup()
            loop.animations = [rise, fade]
            loop.duration = period
            loop.repeatCount = .infinity
            loop.beginTime = start
            loop.isRemovedOnCompletion = false
            loop.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            dot.removeAnimation(forKey: "wave")
            dot.add(loop, forKey: "wave")
        }
        CATransaction.commit()
    }
}

/// What background AI work is doing, under the chat. Its own view, so each heartbeat stage
/// re-renders this line only, not the whole chat panel and transcript.
private struct AssistantBackgroundStatus: View {
    var model: DashboardModel
    var assistant: AssistantService
    var body: some View {
        if model.inference.backgroundBusy {
            HStack(spacing:6) {
                ProgressView().controlSize(.mini)
                Text(model.briefings.busy ? "Preparing today’s brief in the background…" : model.memoryLearning.busy ? "Learning conversation context in the background…" : model.proactive.busy ? "Checking useful suggestions in the background…" : model.emailSummaries.busy ? "Checking incoming mail in the background…" : model.inference.foregroundBusy && !assistant.busy ? "Checking your AI connection…" : "Working in the background…").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
    }
}

/// The message's time, under it, shown only while the pointer is on the message.
/// The chat's rows. The dashboard's long chat uses a lazy stack; the quick-ask pill shows only this
/// opening's few messages in a plain stack, because it sizes its messages area from their height:
/// a lazy stack measures rows outside the visible area by estimate, so its height changed with the
/// area it was given, and the pill resized itself forever (the hang of 12 November).
private struct TranscriptStack<Content: View>: View {
    var lazy: Bool
    @ViewBuilder var content: Content
    var body: some View {
        if lazy { LazyVStack(alignment: .leading, spacing: 10) { content } } else { VStack(alignment: .leading, spacing: 10) { content } }
    }
}

private struct TranscriptHoverTime: View {
    var date: Date
    @Environment(\.transcriptRowHovered) private var hovered
    var body: some View {
        Text(date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened))
            .font(.caption2).foregroundStyle(.secondary)
            .opacity(hovered ? 1 : 0).animation(.easeOut(duration: 0.15), value: hovered)
            .accessibilityHidden(true)
    }
}
private struct TranscriptRowHoverKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var transcriptRowHovered: Bool { get { self[TranscriptRowHoverKey.self] } set { self[TranscriptRowHoverKey.self] = newValue } }
}
private struct TranscriptRowHover: ViewModifier {
    @State private var hovered = false
    func body(content: Content) -> some View { content.environment(\.transcriptRowHovered, hovered).onHover { hovered = $0 } }
}

/// A message's right-click menu: Sources & searches (when the reply saved its context) and Copy.
/// Selectable reply text answers a right-click with its own Copy/Look Up menu and the gaps between
/// lines take no clicks, so a `.contextMenu` here almost never opened. This watches for right-clicks
/// and Control-clicks anywhere on the message instead; left-clicks and drags still select text.
private struct TranscriptMessageMenu: NSViewRepresentable {
    var sources: (() -> Void)?
    var copy: (() -> Void)?
    func makeNSView(context: Context) -> Probe { let view = Probe(); view.sources = sources; view.copy = copy; return view }
    func updateNSView(_ view: Probe, context: Context) { view.sources = sources; view.copy = copy }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.stop() }
    final class Probe: NSView {
        var sources: (() -> Void)?
        var copy: (() -> Void)?
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow(); stop()
            guard window != nil else { return }
            RightClickMenuOwners.add(self)
            monitor = NSEvent.addLocalMonitorForEvents(matching:[.rightMouseDown,.leftMouseDown]) { [weak self] event in
                guard let self, let menu = self.messageMenu(event) else { return event }
                NSMenu.popUpContextMenu(menu, with: event, for: self)
                return nil
            }
        }
        func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil; RightClickMenuOwners.remove(self) }
        /// Only a right-click on this message where it is scrolled into view. The host reports a
        /// visible rect wider than the message, so the point must also be inside its bounds.
        private func messageMenu(_ event: NSEvent) -> NSMenu? {
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control), let window, event.window === window, !isHiddenOrHasHiddenAncestor else { return nil }
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point), visibleRect.contains(point) else { return nil }
            let menu = NSMenu()
            if let sources { menu.addItem(TranscriptMenuItem("Sources & searches…", symbol: "magnifyingglass", run: sources)) }
            if let copy { menu.addItem(TranscriptMenuItem("Copy", symbol: "doc.on.doc", run: copy)) }
            return menu.items.isEmpty ? nil : menu
        }
    }
}
private final class TranscriptMenuItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, symbol: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self; image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }
    @objc private func choose() { run() }
}

/// The mic inside the message box. While listening it turns red and its ring follows your voice.
private struct DictationButton: View {
    @Bindable var dictation: DictationService
    var toggle: () -> Void
    @Environment(\.workspacePalette) private var palette
    var body: some View {
        Button(action: toggle) {
            ZStack {
                if dictation.recording {
                    Circle().fill(Color.red.opacity(0.18)).scaleEffect(1 + 0.45 * dictation.level).animation(.easeOut(duration: 0.12), value: dictation.level)
                    Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.red)
                } else if dictation.preparing || dictation.finishing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "mic").font(.system(size: 14, weight: .medium)).foregroundStyle(palette[.text].opacity(0.6))
                }
            }.frame(width: 30, height: 30).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(dictation.recording ? "Stop listening (Return also stops; Escape cancels)" : "Dictate on this Mac")
        .accessibilityLabel(dictation.recording ? "Stop listening" : "Dictate a message")
    }
}

/// The automatic brief's local times (12 November): three by default, one to six allowed.
private struct BriefRefreshTimesRows: View {
    @Binding var times:[Int]
    private func date(_ minutes:Int)->Date {Calendar.current.date(byAdding:.minute,value:minutes,to:Calendar.current.startOfDay(for:.now)) ?? .now}
    private func minutes(_ date:Date)->Int {let parts=Calendar.current.dateComponents([.hour,.minute],from:date);return (parts.hour ?? 0)*60+(parts.minute ?? 0)}
    var body: some View {
        ForEach(Array(times.enumerated()),id:\.offset) {index,value in
            HStack {
                DatePicker(index == 0 ? "Rewrite Today’s brief at" : "and at",selection:Binding(get:{date(value)},set:{new in var next=times;next[index]=minutes(new);times=next}),displayedComponents:.hourAndMinute)
                if times.count > 1 {Button {var next=times;next.remove(at:index);times=next} label:{Image(systemName:"minus.circle")}.buttonStyle(.borderless).help("Remove this time")}
            }
        }
        HStack {
            if times.count < 6 {Button("Add a time") {times=times+[min(1439,(times.max() ?? 720)+120)]}}
            if times != BriefingRules.defaultRefreshMinutes {Button("Use 07:00, 12:00, 17:00") {times=BriefingRules.defaultRefreshMinutes}}
        }
    }
}
