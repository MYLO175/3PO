import Foundation
import CryptoKit

/// Relevance never grants access. Every page resolves its original support for the requesting feature.
enum ContextKnowledgePurpose: String, CaseIterable {
    case conversation, reviewConversation, brief, suggestions, manualSuggestions, heartbeatSuggestions
    case email, setup, maintenance, inspection
    var humanOnly: Bool { self == .email || self == .setup }
    var includesWorkingChanges: Bool { !humanOnly }
    var usesReviewGuide: Bool { [.email, .reviewConversation, .brief, .suggestions, .manualSuggestions, .heartbeatSuggestions].contains(self) }
    /// Chat reads may show a maintained page written before some cited records changed,
    /// labelled with those changes. Background, advice and maintenance inputs stay exact.
    var readsOutdatedPages: Bool { self == .conversation || self == .reviewConversation }
}

enum ContextFeature: String, CaseIterable, Identifiable {
    case assistant, projects, reminders
    var id: String { rawValue }
    var title: String {
        switch self {
        case .assistant: return "Assistant instructions"
        case .projects: return "Project instructions"
        case .reminders: return "Reminder instructions"
        }
    }
    var defaultText: String {
        switch self {
        case .assistant: return "Use relevant context pages and recent changes to answer naturally and concisely. Read more context when needed, state uncertainty and ask one useful question when essential information is missing. Remember useful enduring context with its original evidence."
        case .projects: return "Use the purpose and current context of existing projects to suggest where work belongs. Call them projects and subprojects, never spaces or folders. Keep project tasks separate from Apple Reminders. Ask what a project is for when that is unclear. Project creation and changes follow the human's request or approval."
        case .reminders: return "Use relevant project and personal context when helping with reminders. Preserve the human's requested date and destination; ask only for essential missing information. Do not infer completion from elapsed time or a missing source."
        }
    }
}

/// Routing descriptions only. Personal facts and policy bodies stay in their scoped pages.
struct ContextTopicRoute: Identifiable {
    var key: String
    var title: String
    var about: String
    var id: String { "area:" + key }
    var input: [String: String] { ["title": title, "description": about, "read": id] }
    static var all: [Self] {
        LifeArea.allCases.map { area in
            let about: String = switch area {
            case .about: "Personal background, priorities and everyday preferences."
            case .studies: "Education, courses, learning goals and study context."
            case .career: "Career goals, job applications and work preferences."
            case .projects: "Personal projects, building interests and longer-term aims."
            case .interests: "Hobbies, interests and activities you enjoy."
            case .wellbeing: "Wellbeing, habits and personal support preferences."
            case .people: "People, groups and relationships mentioned in your context."
            case .home: "Home, family life and everyday living context."
            case .administration: "Personal administration, accounts and organisation preferences."
            case .unsorted: "Useful context that has not yet been assigned to a topic."
            }
            return .init(key: area.rawValue, title: area.title, about: about)
        } + [.init(key: "recent", title: "Recent context", about: "Saved conversation context and recorded changes spanning topics.")]
    }
    static func named(_ key: String) -> Self? { all.first { $0.key == key } }
}

/// The screen and model use the same exact routes to existing policy owners.
enum ContextInstructionRoute: Hashable, Identifiable {
    case feature(ContextFeature), brief, review, calendars
    static var all: [Self] { ContextFeature.allCases.map(Self.feature) + [.brief, .review, .calendars] }
    var id: String {
        let key = switch self { case .feature(let feature): feature.rawValue; case .brief: "brief"; case .review: "review"; case .calendars: "calendars" }
        return "instructions:" + key
    }
    var title: String {
        switch self { case .feature(let feature): feature.title; case .brief: "Brief instructions"; case .review: "Review guidance"; case .calendars: "Calendar guide" }
    }
    var about: String {
        switch self {
        case .feature(.assistant): "How 3PO should respond and help in conversation."
        case .feature(.projects): "How to organise and plan work in existing projects."
        case .feature(.reminders): "How to help with reminders, dates and task destinations."
        case .brief: "What to include in your daily brief and how to write it."
        case .review: "What deserves attention, informed by your Review feedback."
        case .calendars: "What each permitted calendar is for and where events belong."
        }
    }
    var symbol: String {
        switch self { case .feature: "text.alignleft"; case .brief: "sun.max"; case .review: "tray"; case .calendars: "calendar" }
    }
    var input: [String: String] { ["title": title, "description": about, "read": id] }
}

/// Request-local projections. Stored references point to canonical records; no second source archive.
struct ContextKnowledgeRecord {
    var reference: ContextPageReference
    var title: String
    var text: String
    var date: Date
    var areas: [LifeArea] = []
    var memoryID: UUID? = nil
    var projectID: UUID? = nil
    var whatsappChatID: String? = nil
    var relevance: String? = nil
    var input: [String: String] {
        var value = ["id": reference.contextKey, "revision": reference.revision, "title": title,
                     "text": text, "observed": date.ISO8601Format()]
        if let relevance { value["relevance"] = relevance }
        return value
    }
}
extension ContextPageReference {
    var contextKey: String { kind + ":" + key }
}
/// What chat may read for a maintained page: the current versions it depends on and, when
/// some cited records were corrected or edited after it was written, those newer records.
struct ContextPageReadingSupport {
    var references: [ContextPageReference]
    var changes: [ContextKnowledgeRecord] = []
    var outdated = false
}
/// One row of chat's per-request list of what 3PO knows: an exact readable ID, a human or
/// fixed title and a generic line. Never page bodies, synopses or source wording.
struct ContextDirectoryEntry {
    var id: String
    var title: String
    var about: String
    var updated: Date
    /// Lower keeps its place first when the list is capped.
    var priority: Int = 1
}
enum ContextKnowledgeRules {
    static func bytePrefix(_ text: String, maximumBytes: Int) -> String {
        var result = "", count = 0
        for character in text {
            let value = String(character), bytes = value.utf8.count
            guard count + bytes <= maximumBytes else { break }
            result += value; count += bytes
        }
        return result
    }
    static func projectText(title: String, kind: String, notes: String, status: String, due: String?, parent: String?, scope: String) -> String {
        "Title: \(title)\nKind: \(kind)\nStatus: \(status)\nDue: \(due ?? "None recorded")\nParent identity: \(parent ?? "Root")\nContext: \(scope)\nHuman project notes:\n\(notes)"
    }
    static func actionText(confirmed: Int, receipts: [String]) -> String {
        "Verified historical app operations: \(confirmed). This records the app operation only, not real-world completion.\n" + receipts.joined(separator: "\n")
    }
    static func excerpt(_ text: String, offset: Int, limit: Int) -> (text: String, next: Int?, total: Int) {
        let start = min(max(0, offset), text.count)
        let value = String(text.dropFirst(start).prefix(max(0, limit)))
        let end = start + value.count
        return (value, end < text.count ? end : nil, text.count)
    }
    static func fingerprint(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func json(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
    static func current(_ references: [ContextPageReference], records: [ContextKnowledgeRecord]) -> Bool {
        let current = Dictionary(records.map { ($0.reference.contextKey, $0.reference.revision) }, uniquingKeysWith: { first, _ in first })
        return references.allSatisfy { current[$0.contextKey] == $0.revision }
    }
    /// Kinds whose newer version may stand beside an older page. Human dialogue, actions,
    /// project identity/scope and other pages need an exact match.
    static func updatable(_ kind: String) -> Bool { kind == "memory" || kind == "project" || kind == "whatsapp" || kind.hasPrefix("native-") }
    /// Exact current support, or the newer records a page predates. Nil whenever any cited
    /// record is missing for another reason: forgotten, retired, resolved, withdrawn or out of scope.
    static func readingSupport(_ references: [ContextPageReference], records: [ContextKnowledgeRecord],
                               correction: (ContextPageReference) -> [ContextKnowledgeRecord]?) -> ContextPageReadingSupport? {
        let current = Dictionary(records.map { ($0.reference.contextKey, $0) }, uniquingKeysWith: { first, _ in first })
        var support = ContextPageReadingSupport(references: []), kept = Set<String>(), changed = Set<String>()
        func keep(_ reference: ContextPageReference) { if kept.insert(reference.contextKey).inserted { support.references.append(reference) } }
        for reference in references {
            if let record = current[reference.contextKey], record.reference.revision == reference.revision { keep(reference); continue }
            let newer: [ContextKnowledgeRecord]
            if let record = current[reference.contextKey] {
                guard updatable(reference.kind) else { return nil }
                newer = [record]
            } else {
                // Only a correction explains a missing citation; the caller decides which.
                guard let successors = correction(reference), !successors.isEmpty,
                      successors.allSatisfy({ current[$0.reference.contextKey]?.reference == $0.reference }) else { return nil }
                newer = successors
            }
            support.outdated = true
            for record in newer {
                keep(record.reference)
                if changed.insert(record.reference.contextKey).inserted { support.changes.append(record) }
            }
        }
        support.changes.sort { $0.date == $1.date ? $0.reference.contextKey < $1.reference.contextKey : $0.date > $1.date }
        return support
    }
    /// The current version a fact was corrected into, following its correction lineage.
    /// `memories` holds only permitted records, so forgotten facts and withdrawn sources end
    /// the walk; any invalidated, retired or disallowed link also returns nil.
    static func correctedSuccessor(of id: UUID, memories: [UUID: PAMemory], allowed: (PAMemory) -> Bool) -> UUID? {
        guard var cursor = memories[id], cursor.supersededBy != nil else { return nil }
        var seen: Set<UUID> = [id]
        while true {
            guard cursor.sourceInvalidation == nil, cursor.retiredAt == nil, allowed(cursor) else { return nil }
            guard let next = cursor.supersededBy else { return cursor.id }
            guard seen.count < 32, seen.insert(next).inserted, let value = memories[next] else { return nil }
            cursor = value
        }
    }
    /// A cited human message drops out of context once a fact learned from it is corrected.
    /// It counts as corrected only when it was not forgotten and every fact learned from it is
    /// either still current or corrected into a current version; returns those corrections.
    static func turnCorrections(turnID: String, memories: [UUID: PAMemory], current: Set<UUID>, suppressed: Set<String>, allowed: (PAMemory) -> Bool) -> [UUID]? {
        guard !suppressed.contains(turnID) else { return nil }
        var successors: [UUID] = []
        for memory in memories.values.filter({ $0.sourceTurnID == turnID }).sorted(by: { $0.id.uuidString < $1.id.uuidString }) where !current.contains(memory.id) {
            guard memory.supersededBy != nil, let successor = correctedSuccessor(of: memory.id, memories: memories, allowed: allowed) else { return nil }
            successors.append(successor)
        }
        return successors.isEmpty ? nil : successors
    }
    /// Chat's starting list of known pages and projects. When capped, priority and recency
    /// choose what stays; rows are then shown by title so the same state gives the same text.
    static let directoryLimit = 40, directoryMaximumBytes = 5000
    static func knownPages(_ entries: [ContextDirectoryEntry], limit: Int = directoryLimit, maximumBytes: Int = directoryMaximumBytes) -> (rows: [[String: String]], omitted: Int) {
        var seen = Set<String>(), kept: [ContextDirectoryEntry] = [], rows: [[String: String]] = []
        let chosen = entries.sorted { ($0.priority, -$0.updated.timeIntervalSince1970, $0.id) < ($1.priority, -$1.updated.timeIntervalSince1970, $1.id) }
        for entry in chosen where kept.count < limit && seen.insert(entry.id).inserted {
            let title = bytePrefix(entry.title.trimmingCharacters(in: .whitespacesAndNewlines), maximumBytes: 160)
            guard !title.isEmpty else { continue }
            let row = ["id": entry.id, "title": title, "about": bytePrefix(entry.about, maximumBytes: 160)]
            guard json(rows + [row]).utf8.count <= maximumBytes else { continue }
            rows.append(row); kept.append(entry)
        }
        rows.sort { ($0["title", default: ""].lowercased(), $0["id", default: ""]) < ($1["title", default: ""].lowercased(), $1["id", default: ""]) }
        return (rows, Set(entries.map(\.id)).count - rows.count)
    }
    static func matches(_ query: String?, title: String, synopsis: String, key: String, selfLabel: String = "") -> Bool {
        guard let query else { return true }
        let terms = MemoryRetrieval.queryTerms(query, selfLabel: selfLabel)
        return !terms.isDisjoint(with: MemoryRetrieval.tokens(title + " " + synopsis + " " + key))
    }
    /// Retrieval candidates only; lexical overlap never establishes project ownership or plan identity.
    static func projectCandidate(_ record: ContextKnowledgeRecord, title: String, notes: String, selfLabel: String = "") -> Bool {
        guard record.reference.kind == "human" || record.reference.kind == "whatsapp" || record.reference.kind.hasPrefix("native-") else { return false }
        let titleTerms = MemoryRetrieval.queryTerms(title, selfLabel: selfLabel).filter { $0.count >= 3 }
        let textTerms = MemoryRetrieval.tokens(record.text + " " + record.title)
        let overlap = titleTerms.intersection(textTerms)
        if overlap.count >= 2 || (titleTerms.count == 1 && overlap.first.map { $0.count >= 5 } == true) { return true }
        let noteTerms = MemoryRetrieval.tokens(notes).filter { $0.count >= 5 }
        return !overlap.isEmpty && noteTerms.intersection(textTerms).count >= 2
    }
}

