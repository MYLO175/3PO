#if DEBUG
import SwiftUI

/// `--preview-review-inbox --lab-motion`: the real Reminders rows, Review cards, Explore action row and
/// dashboard canvas, with fictional in-memory data, so each motion can be tried and replayed.
/// Reminder ticks save in memory only; nothing reaches Reminders, Calendar or Mail.
struct MotionLabPreview: View {
    var model: DashboardModel
    @State private var ready = false
    @State private var tab = "items"
    @State private var seededDiscoveries: [PADiscovery] = []
    @State private var seededSummaries: [EmailSummary] = []
    @State private var actionChecked = false
    @State private var actionSaving = false
    @State private var actionSaved = false

    private static let failingID = "lab-fails"
    private static let lists = [
        SourceOption(id: "lab-studies", title: "Fictional Studies", account: "Fictional", writable: true),
        SourceOption(id: "lab-home", title: "Fictional Home", account: "Fictional", writable: true)
    ]
    private static func reminders(now: Date = .now) -> [TaskItem] {
        func item(_ id: String, _ list: SourceOption, _ title: String, days: Double?) -> TaskItem {
            TaskItem(id: id, listID: list.id, title: title, due: days.map { Calendar.current.startOfDay(for: now).addingTimeInterval($0 * 86400) }, hasTime: false, sourceLabel: list.title, writable: true, recurring: false, modified: now)
        }
        let studies = lists[0], home = lists[1]
        return [
            item("lab-report", studies, "Submit Orion prototype report", days: 2),
            item("lab-reading", studies, "Read chapter 4 for seminar", days: 0),
            item("lab-slides", studies, "Draft review slides", days: 1),
            item(failingID, home, "Book dentist (this save fails)", days: 0),
            item("lab-plants", home, "Water the plants", days: nil),
            item("lab-bike", home, "Pump bike tyres", days: 3)
        ]
    }
    private static let labAction = ReviewPreparedRow(
        id: "lab-action", title: "Add “Northwind take-home task due” to Calendar", detail: "All day, in three days. Fictional action: approving it saves nothing.",
        destination: "Calendar · Fictional", action: ReviewWorkAction(id: "lab-action", title: "Add take-home task deadline", destination: "Calendar · Fictional", payload: Data()))

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Motion lab · fictional data · in memory · no Apple writes").font(.headline)
                    Text("What to check").font(.subheadline.weight(.semibold)).padding(.top, 4)
                    Text("• Tick a reminder: the circle fills with a tick, the title strikes through and dims, then the row closes up. “Book dentist” fails to save and returns to normal.")
                    Text("• Dismiss a Review card: it fades and slides aside, the gap closes and the red count and the medium tile’s number roll down. Undo brings it back the same way.")
                    Text("• Approve the Explore action: the row turns green in place with a tick.")
                    Text("• Dashboards tab: switching with the top-bar icons cross-fades quickly; dragging and resizing in Edit layout do not animate.")
                    Text("• With Reduce Motion, or Settings → Appearance → Motion set to Reduced, all of this happens instantly.")
                }.font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 8) {
                    Button("Reset") { reset() }.keyboardShortcut("r", modifiers: [.command])
                    Picker("", selection: $tab) { Text("Reminders and Review").tag("items"); Text("Dashboards").tag("dashboards") }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            Divider()
            if ready {
                if tab == "items" { itemsLab } else { WorkspaceView(model: model) }
            } else { Spacer() }
        }
        .padding(16).frame(minWidth: 1150, minHeight: 760, alignment: .topLeading)
        .sheet(item: Binding(get: { tab == "items" ? model.reviewPresentation : nil }, set: { model.reviewPresentation = $0 })) { ProductionReviewConversationView(model: model, conversationID: $0.id) }
        // Editors would open native sessions; the lab is about motion only.
        .onChange(of: model.editTarget != nil) { if model.editTarget != nil { model.editTarget = nil } }
        .task { await seed() }
    }

    private var itemsLab: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Reminders").font(.subheadline.weight(.semibold))
                DashboardView(model: model).remindersPanel.widgetMenuHost()
                    .frame(width: 320, height: 430).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
                if let error = model.writeError { Text(error).font(.caption).foregroundStyle(.orange).frame(width: 320, alignment: .leading) }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Review inbox").font(.subheadline.weight(.semibold))
                    ReviewInboxBadge(count: model.reviewInboxPendingCount)
                    Spacer()
                    if model.proactive.canUndo { Button("Undo suggestion dismissal") { model.proactive.undo(model) } }
                    if model.emailSummaries.canUndoDismiss { Button("Undo email dismissal") { model.emailSummaries.undoDismiss(model) } }
                }.controlSize(.small)
                PATasksView(model: model).widgetMenuHost()
                    .padding(14).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
            }.frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 8) {
                Text("Medium Review tile").font(.subheadline.weight(.semibold))
                PATasksView(model: model).environment(\.widgetLayout, .medium).padding(14)
                    .frame(width: 360, height: 170).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
                Text("Explore action").font(.subheadline.weight(.semibold)).padding(.top, 8)
                VStack(alignment: .leading, spacing: 12) {
                    ReviewPreparedRowView(row: Self.labAction, saved: actionSaved, reserved: actionSaving, selection: $actionChecked)
                    HStack {
                        Spacer()
                        Button(actionSaved ? "Done" : actionChecked ? "Approve 1 action" : "No actions") { approve() }.disabled(actionSaving || actionSaved)
                    }
                }.padding(14).frame(width: 360).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
                Text("The same row the Explore sheet uses. The real sheet opens from a card’s Explore actions; its own Approve runs the Review queue, which this preview blocks.").font(.caption).foregroundStyle(.secondary).frame(width: 360, alignment: .leading)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func approve() {
        guard actionChecked, !actionSaving else { return }
        actionSaving = true
        Task {
            // Stands in for the save; then the row shows its completed state.
            try? await Task.sleep(for: .milliseconds(450))
            actionSaving = false; actionSaved = true; actionChecked = false
        }
    }

    private func reset() {
        model.reminderData = .init(sources: Self.lists, reminders: Self.reminders())
        model.writeError = nil
        try? model.proactive.seedAdviceFixture(seededDiscoveries, model: model)
        try? model.emailSummaries.seedAdviceFixture(seededSummaries)
        actionChecked = false; actionSaving = false; actionSaved = false
    }

    private func seed() async {
        guard !ready else { return }
        try? ReviewInboxEvaluation.seedCardsPreview(model)
        seededDiscoveries = model.proactive.state.records
        seededSummaries = model.emailSummaries.records
        model.reminderData = .init(sources: Self.lists, reminders: Self.reminders())
        model.previewReminderCompletion = { item in
            try await Task.sleep(for: .milliseconds(250))
            if item.id == Self.failingID { throw ActionFailure.message("Fictional save failed, so the reminder stays.") }
        }
        // Two fictional dashboards in place of the defaults, whose widgets could read sources when mounted.
        let store = model.workspace, defaults = store.state.pages.map(\.id)
        store.addPage("Motion lab A", symbol: nil); store.addWidget(.reminders); store.addWidget(.tasks)
        let first = store.selected.id
        store.addPage("Motion lab B", symbol: nil); store.addWidget(.tasks, size: .large)
        for id in defaults { store.removePage(id) }
        store.select(first)
        ready = true
    }
}
#endif
