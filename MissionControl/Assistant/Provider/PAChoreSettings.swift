import Foundation
import Observation

/// The reasoning levels both providers accept (ChatGPT's subscription responses and Claude Code's `--effort`).
enum PAReasoningEffort: String, CaseIterable, Identifiable, Sendable {
    case low, medium, high
    var id: String { rawValue }
    var title: String { switch self { case .low: "Low"; case .medium: "Medium"; case .high: "High" } }
}

/// Kinds of AI work that each have their own model and reasoning setting (12 November).
/// Plumbing (safety checks before writes, mail search planning, connection checks and
/// fictional evaluations) is not user-facing and always runs at medium on the main model.
enum PAChoreGroup: String, CaseIterable, Identifiable, Sendable {
    case chat, email, background, plumbing
    var id: String { rawValue }
    var defaultEffort: PAReasoningEffort {
        switch self { case .chat: .low; case .email, .plumbing: .medium; case .background: .high }
    }
    /// Groups the human can change. Email checking keeps its own saved values (`EmailSummaryService`).
    static let adjustable: [PAChoreGroup] = [.chat, .email, .background]
}

extension AIRequestPurpose {
    /// The one place every purpose is given a group. No `default`: a new purpose fails to
    /// compile until it is placed here.
    var choreGroup: PAChoreGroup {
        switch self {
        case .conversation, .setup: .chat
        case .emailReview, .replyDraft: .email
        case .brief, .suggestions, .learning, .organisation, .placement, .reviewFeedback: .background
        case .intentCheck, .mailSearch, .connectionCheck, .diagnostic: .plumbing
        }
    }
}

/// Saved per-group choices. Model choices are kept per provider, so switching provider
/// and back restores them; a choice outside the provider's catalogue falls back to the
/// main model without being erased. Email checking reads its existing keys and never writes them here.
@MainActor @Observable final class PAChoreSettings {
    enum Keys {
        static func effort(_ group: PAChoreGroup) -> String { "choreEffort." + group.rawValue }
        static func model(_ group: PAChoreGroup, _ provider: PAProvider) -> String { "choreModel." + group.rawValue + "." + provider.rawValue }
        /// Owned by `EmailSummaryService`; read here only.
        static let emailModel = "emailSummaryModel", emailEffort = "emailSummaryEffort"
    }
    @ObservationIgnored private let defaults: UserDefaults
    /// Touched on every write so views reading these settings redraw.
    private var revision = 0
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func effort(_ group: PAChoreGroup) -> PAReasoningEffort {
        _ = revision
        switch group {
        case .plumbing: return .medium
        case .email: return defaults.string(forKey: Keys.emailEffort).flatMap(PAReasoningEffort.init(rawValue:)) ?? group.defaultEffort
        case .chat, .background: return defaults.string(forKey: Keys.effort(group)).flatMap(PAReasoningEffort.init(rawValue:)) ?? group.defaultEffort
        }
    }
    /// The saved model for a group and provider; empty means "Same as main model".
    func model(_ group: PAChoreGroup, provider: PAProvider) -> String {
        _ = revision
        switch group {
        case .plumbing: return ""
        case .email: return defaults.string(forKey: Keys.emailModel) ?? ""
        case .chat, .background: return defaults.string(forKey: Keys.model(group, provider)) ?? ""
        }
    }
    /// False refuses the change: unknown levels, plumbing, and email (changed through `EmailSummaryService`).
    @discardableResult func setEffort(_ raw: String, for group: PAChoreGroup) -> Bool {
        guard group == .chat || group == .background, let effort = PAReasoningEffort(rawValue: raw) else { return false }
        defaults.set(effort.rawValue, forKey: Keys.effort(group)); revision &+= 1
        return true
    }
    /// Empty clears to "Same as main model". A model of another provider is refused.
    @discardableResult func setModel(_ model: String, for group: PAChoreGroup, provider: PAProvider) -> Bool {
        guard group == .chat || group == .background, model.isEmpty || PAProvider(model: model) == provider else { return false }
        if model.isEmpty { defaults.removeObject(forKey: Keys.model(group, provider)) } else { defaults.set(model, forKey: Keys.model(group, provider)) }
        revision &+= 1
        return true
    }

    /// What a job captures before it yields. `mainModel` is the job's captured main model and
    /// decides the provider; `catalogue` is that provider's model list (empty while unknown,
    /// when a saved choice is trusted the way the main model is).
    func choice(for purpose: AIRequestPurpose, mainModel: String, catalogue: [String]) -> PAInferenceChoice {
        let group = purpose.choreGroup, provider = PAProvider(model: mainModel)
        let saved = model(group, provider: provider)
        let usable = !saved.isEmpty && PAProvider(model: saved) == provider && (catalogue.isEmpty || catalogue.contains(saved))
        return .init(model: usable ? saved : mainModel, effort: effort(group).rawValue)
    }
}
