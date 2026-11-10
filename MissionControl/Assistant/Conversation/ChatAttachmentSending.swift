import Foundation

extension AssistantService {
    /// Sends a message with dropped documents. It goes through the ordinary send (and its busy
    /// guards); the documents are handed over for that one synchronous call and then cleared.
    @discardableResult func send(model: DashboardModel, topicID: UUID?, prompt: String, focusAreas: [LifeArea]?, images: [ChatImageAttachment], documents: [ChatDocumentAttachment]) -> Bool {
        guard !documents.isEmpty else { return send(model: model, topicID: topicID, prompt: prompt, focusAreas: focusAreas, images: images) }
        do { try self.documents.validate(documents, registration: connection.activeID) } catch { self.error = error.localizedDescription; return false }
        // The ordinary foreground check counts only text and images; a documents-only message
        // still pauses background work before it starts.
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, images.isEmpty, !busy, !connection.busy, connection.hasSession, connection.inferenceVerified, !connection.usagePaused {
            model.foregroundSendStarted()
        }
        stagedDocuments = documents
        defer { stagedDocuments = [] }
        return send(model: model, topicID: topicID, prompt: prompt, focusAreas: focusAreas, images: images)
    }
}
