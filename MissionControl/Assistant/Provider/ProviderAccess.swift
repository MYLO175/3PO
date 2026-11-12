import Foundation

/// Provider-neutral access controls for views shared by ChatGPT and Claude.
extension DashboardModel {
    var providerAccessMessage: String { switch inference.provider { case .chatGPT: chatGPT.message; case .claudeCode: claude.message; case .claudeAPI: claudeAPI.message } }
    func checkProviderAccess() {
        switch inference.provider {
        case .chatGPT: chatGPT.testConnection()
        case .claudeCode: Task { await claude.checkAccess() }
        case .claudeAPI: Task { await claudeAPI.checkAccess() }
        }
    }
}
