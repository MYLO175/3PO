import Foundation

/// The records chat saves for a fact the human states and for their correction of one. The human's
/// message is kept as the original words; no quote is matched and no AI intent check runs (12 November).
/// Forget and resolve keep their quote and check in `PAToolSession`.
enum PAMemorySaves {
    static func fact(_ text: String, kind: MemoryKind, explicit: Bool, certainty: MemoryCertainty?, durability: MemoryDurability?, connections: [MemoryConnection]?,
                     scope: UUID?, registration: String, turnID: String, human: String) -> PAMemory {
        PAMemory(registration: registration, text: text, kind: kind, explicit: explicit, provenance: "PA tool from human conversation", sourceTurnID: turnID,
                 evidence: MemoryEvidence.originalWords(human), sourceDate: .now, conversationID: scope, certainty: certainty, durability: durability, connections: connections)
    }
    /// A new version of `record`; `PAMemoryStore.correct` keeps the old wording and evidence as history.
    static func correction(of record: PAMemory, text: String, turnID: String, human: String) -> PAMemory {
        var revised = record
        revised.id = UUID(); revised.text = text; revised.explicit = true; revised.connections = nil; revised.organisation = nil
        revised.certainty = .stated; revised.durability = nil; revised.evidence = MemoryEvidence.originalWords(human)
        revised.sourceTurnID = turnID; revised.sourceDate = .now; revised.provenance = "Corrected from your PA conversation"
        revised.source = nil; revised.supportingSources = nil; revised.sourceState = nil; revised.sourceInvalidation = nil
        return revised
    }
}
