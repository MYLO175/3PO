import Foundation

extension PAProvider {
    var usageURL: URL {
        switch self {
        case .chatGPT: URL(string: "https://chatgpt.com/settings/usage")!
        case .claudeCode: URL(string: "https://claude.ai/settings/usage")!
        case .claudeAPI: URL(string: "https://platform.claude.com/settings/billing")!
        }
    }
    var usageLinkTitle: String { switch self { case .chatGPT: "Manage ChatGPT usage"; case .claudeCode: "See Claude plan usage"; case .claudeAPI: "See API credits" } }
    var allowanceTitle: String { switch self { case .chatGPT: "Your ChatGPT allowance"; case .claudeCode: "Your Claude allowance"; case .claudeAPI: "Your API credits" } }
    /// True for the error each provider reports when its plan's usage limit stops a request.
    static func isUsageLimitError(_ text: String) -> Bool {
        text.contains("subscription_sharing_usage_limit_exceeded") || text.contains("usage limit was reached") || text.contains("API credits are used up")
    }
}
