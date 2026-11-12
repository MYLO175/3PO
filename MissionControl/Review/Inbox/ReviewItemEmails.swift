import SwiftUI

/// The emails inside one Review item, newest first. Every email stays viewable, an email with
/// its own prepared actions keeps its own Explore, and a wrongly linked email can be split out.
struct ReviewItemEmails: View {
    var model: DashboardModel
    var item: ReviewInboxItemCard
    @Binding var expanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                Label(expanded ? "Hide emails" : "Show \(item.group.emailCount) emails", systemImage: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption)
            }.buttonStyle(.borderless)
            if expanded {
                ForEach(item.emails) { email in row(email) }
                if let error = model.reviewMatters.error { Text(error).font(.caption).foregroundStyle(.orange) }
            }
        }
    }

    private func row(_ email: ReviewInboxItemEmail) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(email.message.subject.isEmpty ? "(No subject)" : email.message.subject).font(.caption.weight(.semibold)).lineLimit(1)
            Text(meta(email)).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            if !email.line.isEmpty { Text(PAProse.display(email.line)).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            HStack(spacing: 8) {
                Button("View email") { model.reviewMatters.markSeen(item.group.matterID); model.select(email.message) }
                if let card = email.card, card.message.id != item.exploreCard.message.id, !card.discoveries.isEmpty {
                    Button("Explore actions") { model.openReviewSource(card.message) }
                }
                Spacer()
                if item.group.matterID != nil, item.group.emailCount > 1 {
                    Button("Split out") { model.splitReviewEmail(email, from: item) }
                        .help("Show this email as its own Review item. 3PO will not put it back in this item.")
                }
            }.controlSize(.mini)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
    }

    private func meta(_ email: ReviewInboxItemEmail) -> String {
        var parts = [ReviewSourceLine.text(.email(email.message))]
        if let link = email.link { parts.append(link.label) }
        if email.dismissed { parts.append("Dismissed earlier") }
        return parts.joined(separator: " · ")
    }
}
