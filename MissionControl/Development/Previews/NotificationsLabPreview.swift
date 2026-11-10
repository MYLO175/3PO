#if DEBUG
import SwiftUI
import UserNotifications
import Observation

/// `--preview-settings --lab-notifications`: the real notification switches and permission line,
/// sample notifications built from fictional records, and a small fictional Review list that a
/// notification click scrolls and highlights. In-memory storage; sources, helpers and AI never start.
/// macOS is only asked for permission when the human flips the switch or presses Allow.
struct NotificationsLabPreview: View {
    @Bindable var model: DashboardModel
    @State private var store = NotificationsLabStore()
    @State private var highlighted: String?
    @State private var status: String?

    private let checks = [
        "Turn “Notify when review items are ready” off and on. macOS asks once for “3PO Preview (notifications)”. The line under the switch then says Allowed, or Turned off in System Settings with a button that opens the Notifications pane.",
        "Send a sample suggestion and a sample question. The banner shows the card’s title, then “sender · explanation”, or the question itself, with no codes like calendar_4.",
        "Click a banner. This window comes forward and the matching card scrolls into view with a brief outline. Dismiss a card first and its banner just opens the list.",
        "The Dock icon shows the number of cards. Dismissing cards lowers it, none clears it, and the Dock switch hides it."
    ]

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Form {
                Section("What to check") {
                    ForEach(Array(checks.enumerated()), id: \.offset) { _, text in
                        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "circle.fill").font(.system(size: 5)) }
                    }
                }
                Section("Notifications") { NotificationSettingsRows(model: model) }
                Section("Samples (fictional)") {
                    HStack {
                        Button("Send a sample suggestion") { send(store.samples[0]) }
                        Button("Send a sample question") { send(store.samples[2]) }
                    }
                    if let status { Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            .formStyle(.grouped)
            .frame(width: 440)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Review inbox (fictional)").font(.headline)
                    Spacer()
                    Button("Restore cards") { store.cards = store.samples }.controlSize(.small).disabled(store.cards.count == store.samples.count)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(store.cards) { card in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(PAProse.display(card.title)).font(.callout.weight(.semibold))
                                    Text(card.sourceLine).font(.caption).foregroundStyle(.secondary)
                                    Text(PAProse.display(card.explanation)).font(.callout)
                                    HStack {
                                        Button("Send its notification") { send(card) }
                                        Spacer()
                                        Button("Dismiss") { store.cards.removeAll { $0.id == card.id } }
                                    }.controlSize(.small).padding(.top, 4)
                                }
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                                .reviewCardHighlight(highlighted == card.id)
                            }
                            if store.cards.isEmpty { Text("Nothing waiting for review").foregroundStyle(.secondary) }
                            // Spacer cards so scrolling to a card is visible.
                            ForEach(0..<6, id: \.self) { index in
                                Text("Older fictional item \(index + 1)").font(.callout).foregroundStyle(.tertiary)
                                    .padding(12).frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
                                    .background(Color.primary.opacity(0.02), in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }
                    .reviewNotificationFocus(registration: model.inference.activeID, proxy: proxy, highlighted: $highlighted)
                }
            }
            .padding(20)
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 900, minHeight: 620)
        .onAppear {
            let store = store
            NotificationCoordinator.shared.labCardLookup = { target in store.cards.contains { $0.id == target.recordID } ? target.recordID : nil }
            NotificationCoordinator.shared.labCount = store.cards.count
        }
        .onChange(of: store.cards.count) { NotificationCoordinator.shared.labCount = store.cards.count }
        .onDisappear {
            NotificationCoordinator.shared.labCardLookup = nil
            NotificationCoordinator.shared.labCount = nil
        }
    }

    private func content(_ card: NotificationsLabStore.Card) -> ReviewNotificationContent {
        let registration = model.inference.activeID
        return card.isQuestion
            ? ReviewNotificationRules.question(recordID: card.id, registration: registration, question: card.title)
            : ReviewNotificationRules.suggestion(recordID: card.id, registration: registration, title: card.title,
                                                 sender: ReviewNotificationRules.senderName(card.sender), explanation: card.explanation)
    }

    /// Posts only after macOS has allowed it; never asks for permission itself.
    private func send(_ card: NotificationsLabStore.Card) {
        let value = content(card)
        Task {
            await NotificationCoordinator.shared.refreshAuthorization()
            guard NotificationCoordinator.shared.allowed else {
                status = "Not sent: notifications are not allowed yet. Use the switch above first."
                return
            }
            do {
                let request = UNNotificationRequest(identifier: "missioncontrol-lab-" + card.id + "-" + UUID().uuidString, content: UNMutableNotificationContent(value), trigger: nil)
                try await UNUserNotificationCenter.current().add(request)
                status = "Sent “" + value.title + "”. Click the banner, or find it in Notification Centre."
            } catch {
                status = "macOS refused the notification: " + error.localizedDescription
            }
        }
    }
}

@MainActor @Observable final class NotificationsLabStore {
    struct Card: Identifiable, Equatable {
        var id: String
        var isQuestion = false
        var title: String
        var sender = ""
        var explanation = ""
        var sourceLine: String
    }
    let samples: [Card] = [
        .init(id: "lab-suggestion-studio", title: "Design studio moved to Thursday", sender: "Sam Patel <sam.patel@example.invalid>",
              explanation: "Your tutor moved Tuesday’s design studio to Thursday at 10:00 in Room 2.14. Move `calendar_4` to match and bring printed drafts? [mail_1]",
              sourceLine: "Sam Patel · University · 9 Nov 08:12"),
        .init(id: "lab-suggestion-parcel", title: "Parcel waiting at the post office", sender: "Parcel Desk <no-reply@example.invalid>",
              explanation: "Collect it before 17:30 on Friday. Add a reminder for Friday afternoon?",
              sourceLine: "Parcel Desk · Personal · 8 Nov 17:40"),
        .init(id: "lab-question-essay", isQuestion: true, title: "Should the essay draft go in the Dissertation project or stay in Coursework?",
              sourceLine: "Based on Essay plan, Dissertation"),
        .init(id: "lab-suggestion-lunch", title: "Lunch with Alex moved to 13:30", sender: "Alex Morgan <alex@example.invalid>",
              explanation: "Alex can only make 13:30 now. Move the lunch [calendar_2] by half an hour?",
              sourceLine: "Alex Morgan on WhatsApp · 9 Nov 07:55")
    ]
    var cards: [Card]
    init() { cards = samples }
}
#endif
