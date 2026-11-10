import Foundation
import SwiftData

@main struct ContextPageChecks {
    @MainActor static func main() throws {
        var checks = 0
        func check(_ condition: Bool, _ message: String) {
            precondition(condition, message); checks += 1
        }
        func expectFailure(_ message: String, _ action: () throws -> Void) {
            do { try action(); preconditionFailure(message) } catch { checks += 1 }
        }
        func container() throws -> ModelContainer {
            try ModelContainer(for: CachedDashboard.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        }
        func object(_ data: Data) throws -> [String: Any] { try JSONSerialization.jsonObject(with: data) as! [String: Any] }
        func bytes(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) }
        /// The saved pages as one record: assembled from the index and its parts, or the earlier single record before conversion.
        func saved(_ repository: LocalRecordRepository) throws -> Data? {
            guard let indexData = try repository.read(ContextPageStore.indexKey) else { return try repository.read("contextPages") }
            let index = try object(indexData)
            func part(_ key: String) throws -> Any { try JSONSerialization.jsonObject(with: repository.read(key)!) }
            var result = try part(ContextPageStore.rootKey) as! [String: Any]
            result["pages"] = try (index["pages"] as! [String]).map { try part(ContextPageStore.pageKey($0)) }
            if let versions = index["versions"] as? [String] { result["versions"] = try versions.map { try part(ContextPageStore.versionKey(UUID(uuidString: $0)!)) } }
            result["checkpoints"] = try (index["checkpoints"] as! [String]).map { try part(ContextPageStore.checkpointKey($0)) }
            return try bytes(result)
        }
        /// Every stored record, byte for byte.
        func all(_ container: ModelContainer) throws -> [String: Data] {
            Dictionary(uniqueKeysWithValues: try ModelContext(container).fetch(FetchDescriptor<CachedDashboard>()).map { ($0.key, $0.data) })
        }
        let clock = Date(timeIntervalSince1970: 2_000_000_000)
        let account = "fictional-account", other = "fictional-other"
        let fact1 = ContextPageReference(kind: "memory", key: "fact-1", revision: "v1")
        let fact2 = ContextPageReference(kind: "workspace", key: "project-2", revision: "v1")
        func sample(_ key: String = "everyday", registration: String = "fictional-account", kind: ContextPage.Kind = .overview,
                    owner: ContextPage.Owner = .human, references: [ContextPageReference] = []) -> ContextPage {
            .init(registration: registration, kind: kind, key: key, owner: owner, title: "Fictional context", synopsis: "Optics and study context", markdown: "# About my fictional work\n\nKeep qualifications intact.\n", references: references, created: clock)
        }

        let db = try container(), repository = LocalRecordRepository(container: db)
        let absent = ContextPageStore(container: db)
        check(absent.isReadable && absent.canSave && absent.pages(registration: account).isEmpty, "Absent store must be readable and empty")
        check(try saved(repository) == nil, "Opening an absent store must not write")
        check(absent.checkpoint(registration: account) == nil && absent.history(id: "missing", registration: account).isEmpty, "Missing lookup stays absent")
        check(absent.identityStatus(id: sample().id, registration: account) == .missing, "A readable empty store reports a missing identity")
        check(try saved(repository) == nil, "Identity inspection must not create an absent record")
        let unavailable = ContextPageStore(container: nil)
        check(!unavailable.isReadable && !unavailable.canSave && unavailable.error != nil, "Missing storage cannot pretend to save")
        check(unavailable.identityStatus(id: sample().id, registration: account) == .unavailable, "Unavailable storage must not report an identity as missing")
        expectFailure("Unavailable storage accepted a write") { _ = try unavailable.save(sample(), expectedRevision: nil) }
        check(unavailable.pages(registration: account).isEmpty, "No phantom page after failed save")

        let identity = sample().id
        var renamed = sample(); renamed.title = "Renamed without changing identity"
        check(renamed.id == identity && sample(registration: other).id != identity, "Page identity must survive rename and include registration")
        check(sample("a:b", registration: "c").id != sample("b", registration: "c:a").id, "Encoded components cannot collide through separators")
        check(sample("é/🍐", kind: .project).id == sample("é/🍐", kind: .project).id, "Unicode keys remain stable")
        check(sample("same", kind: .project).id != sample("same", kind: .topic).id, "Page kind participates in identity")
        check(ContextPageReference(kind: "a:b", key: "c", revision: "x").id != ContextPageReference(kind: "a", key: "b:c", revision: "x").id, "Reference identity must be collision-free")
        check(ContextPageReference(kind: fact1.kind, key: fact1.key, revision: "v2").id == fact1.id, "Reference version is separate from identity")

        let original = try absent.save(sample(references: [fact2, fact1]), expectedRevision: nil, now: clock)
        check(original.id == identity && original.revision != sample().revision && original.created == clock, "Committed page retains stable identity with a fresh revision")
        check(original.references.map(\.id) == original.references.map(\.id).sorted(), "References are deterministic")
        check(absent.pages(registration: other).isEmpty && absent.page(id: original.id, registration: other) == nil, "Account scope precedes lookup")
        check(absent.identityStatus(id: original.id, registration: account) == .available, "A supported current row reports an available identity")
        check(absent.identityStatus(id: original.id, registration: other) == .missing && absent.identityStatus(id: sample("missing").id, registration: account) == .missing, "Identity lookup requires the exact ID and account")
        let reload = ContextPageStore(container: db)
        check(reload.page(id: original.id, registration: account) == original, "Markdown and metadata must roundtrip")
        check(reload.history(id: original.id, registration: account).map(\.page) == [original], "First save creates immutable history")
        let beforeDuplicate = try saved(repository)
        expectFailure("Create-only overwrite accepted") { _ = try absent.save(sample(), expectedRevision: nil) }
        expectFailure("Wrong editor revision accepted") { _ = try absent.save(sample(), expectedRevision: UUID()) }
        check(try saved(repository) == beforeDuplicate, "Rejected edits leave bytes exact")
        var edit = original; edit.markdown += "\nA later explicit clarification."
        let revised = try absent.save(edit, expectedRevision: original.revision, now: clock.addingTimeInterval(60))
        check(revised.id == original.id && revised.revision != original.revision && revised.created == original.created, "Edit creates a new revision within the same page")
        check(absent.history(id: original.id, registration: account).first?.page == original, "Editing must not alter the old version")
        check(absent.history(id: original.id, registration: account).last?.parentRevision == original.revision, "History keeps parent lineage")
        let beforeStaleInstance = try saved(repository)
        expectFailure("A stale second instance overwrote the latest page") { _ = try reload.save(edit, expectedRevision: original.revision) }
        check(try saved(repository) == beforeStaleInstance, "Failed second-instance CAS retains persisted state")
        check(reload.reload() && reload.page(id: original.id, registration: account) == revised, "Explicit reload adopts the committed owner")
        let otherPage = try reload.save(sample("other", registration: other, kind: .note), expectedRevision: nil, now: clock)
        check(reload.pages(registration: other) == [otherPage], "Second account remains isolated")
        check(absent.reload(), "Reload before restore")
        let restored = try absent.restore(id: original.id, registration: account, revision: original.revision, expectedRevision: revised.revision, now: clock.addingTimeInterval(120))
        let lineage = absent.history(id: original.id, registration: account)
        check(restored.markdown == original.markdown && restored.references == original.references, "Restore copies the chosen exact historical snapshot")
        check(restored.revision != original.revision && restored.revision != revised.revision && lineage.count == 3, "Restore appends instead of rewinding")
        check(lineage.last?.parentRevision == revised.revision && lineage.last?.restoredFrom == original.revision, "Restore records both parent and selected ancestor")
        check(absent.history(id: original.id, registration: other).isEmpty, "History cannot cross accounts")
        expectFailure("Wrong-account restore succeeded") { _ = try absent.restore(id: original.id, registration: other, revision: original.revision, expectedRevision: restored.revision) }
        expectFailure("Missing version restore succeeded") { _ = try absent.restore(id: original.id, registration: account, revision: UUID(), expectedRevision: restored.revision) }

        let firstChanges = try absent.changes(registration: account, currentReferences: [fact1, fact2])
        check(firstChanges.added.count == 2 && firstChanges.changed.isEmpty && firstChanges.removed.isEmpty, "Before consolidation, all current snapshots are pending")
        let cp = ContextPageCheckpoint(registration: account, references: [fact2, fact1])
        var consolidated = restored; consolidated.synopsis = "Consolidated optics context"
        let batch = try absent.saveBatch([consolidated], expectedRevisions: [restored.id: restored.revision], checkpoint: cp, now: clock.addingTimeInterval(180))
        let checkpoint = absent.checkpoint(registration: account)!
        check(batch.count == 1 && checkpoint.references.map(\.id) == checkpoint.references.map(\.id).sorted(), "Pages and checkpoint commit together")
        check(try absent.changes(registration: account, currentReferences: [fact2, fact1]).isEmpty, "Acknowledged current snapshots stop being pending")
        let changedFact = ContextPageReference(kind: fact1.kind, key: fact1.key, revision: "corrected-v2")
        let newFact = ContextPageReference(kind: "humanTurn", key: "turn-3", revision: "turn-v1")
        let changes = try absent.changes(registration: account, currentReferences: [changedFact, newFact])
        check(changes.changed == [.init(previous: fact1, current: changedFact)] && changes.added == [newFact] && changes.removed == [fact2], "Working changes retain exact additions, corrections and removals")
        check(!changes.isEmpty && changes.unchangedCount == 0, "Nonempty changes are explicit")
        check(try absent.changes(registration: other, currentReferences: [fact1]).added == [fact1], "Another account's checkpoint cannot acknowledge changes")
        expectFailure("Duplicate reference identity accepted") { _ = try absent.changes(registration: account, currentReferences: [fact1, changedFact]) }
        let beforeBadBatch = try saved(repository)
        expectFailure("Stale checkpoint allowed partial page save") {
            _ = try absent.saveBatch([sample("batch-rejected", kind: .project)], checkpoint: cp, expectedCheckpointRevision: UUID())
        }
        check(try saved(repository) == beforeBadBatch && absent.page(id: sample("batch-rejected", kind: .project).id, registration: account) == nil, "A rejected checkpoint cannot publish a partial page")
        expectFailure("Checkpoint account mismatch accepted") { _ = try absent.saveBatch([sample("mixed", registration: other)], checkpoint: cp, expectedCheckpointRevision: checkpoint.revision) }
        expectFailure("Duplicate batch page accepted") { _ = try absent.saveBatch([sample("repeat"), sample("repeat")]) }
        expectFailure("Extraneous expected revision accepted") { _ = try absent.saveBatch([sample("extra")], expectedRevisions: ["unrelated": UUID()]) }
        var invalidBatchPage = sample("invalid-batch")
        invalidBatchPage.markdown = String(repeating: "b", count: ContextPageLimits.maximumMarkdownBytes + 1)
        expectFailure("Invalid second page allowed first page to commit") {
            _ = try absent.saveBatch([sample("valid-but-uncommitted"), invalidBatchPage], checkpoint: cp, expectedCheckpointRevision: checkpoint.revision)
        }
        check(try saved(repository) == beforeBadBatch, "Batch field failure preserves pages and checkpoint atomically")
        let checkpoint2 = try absent.saveCheckpoint(.init(registration: account, references: [changedFact, newFact]), expectedRevision: checkpoint.revision, now: clock.addingTimeInterval(240))
        check(checkpoint2.revision != checkpoint.revision && checkpoint2.id == checkpoint.id, "Checkpoint identity is stable and its revision changes")
        let beforeRestoreCheckpoint = absent.checkpoint(registration: account)
        _ = try absent.restore(id: original.id, registration: account, revision: original.revision, expectedRevision: batch[0].revision, now: clock.addingTimeInterval(300))
        check(absent.checkpoint(registration: account) == beforeRestoreCheckpoint, "Restore never acknowledges pending canonical changes")
        check(ContextPageStore(container: db).checkpoint(registration: account) == checkpoint2, "Checkpoint survives reopen")

        let beforeForget = try saved(repository)
        let forgetCurrent = absent.page(id: original.id, registration: account)!
        expectFailure("Wrong account forgot a human page") { try absent.forget(id: original.id, registration: other, expectedRevision: forgetCurrent.revision) }
        expectFailure("Stale revision forgot a human page") { try absent.forget(id: original.id, registration: account, expectedRevision: UUID()) }
        check(try saved(repository) == beforeForget, "Rejected Forget leaves every record intact")
        try absent.forget(id: original.id, registration: account, expectedRevision: forgetCurrent.revision)
        check(absent.page(id: original.id, registration: account) == nil && absent.history(id: original.id, registration: account).isEmpty, "Human Forget removes exact page and lineage")
        check(absent.pages(registration: other) == [otherPage] && absent.checkpoint(registration: account) == checkpoint2, "Forget preserves other accounts and pending consolidation metadata")
        expectFailure("Forgotten lineage could be restored") { _ = try absent.restore(id: original.id, registration: account, revision: original.revision, expectedRevision: forgetCurrent.revision) }
        let afterForget = ContextPageStore(container: db)
        check(afterForget.history(id: original.id, registration: account).isEmpty && afterForget.pages(registration: other) == [otherPage], "Forget survives reopen without affecting sibling records")

        let projectionDB = try container(), projections = ContextPageStore(container: projectionDB)
        let candidates = (0..<36).map { index -> ContextPage in
            var page = sample("directory-\(index)", kind: .project, owner: .generated, references: [fact1])
            page.synopsis = String(repeating: "s", count: 500); return page
        }
        let many = try projections.saveBatch(candidates, now: clock)
        expectFailure("Generated projections can be forgotten without canonical source changes") { try projections.forget(id: many[0].id, registration: account, expectedRevision: many[0].revision) }
        let directory = try projections.directory(registration: account, maximumBytes: 1_600, isEligible: { _ in true })
        check(directory.omittedCount > 0 && directory.entries.count + directory.omittedCount == many.count, "Bounded directory reports omitted pages")
        check(try directory.encoded().count <= 1_600 && projections.pages(registration: account).count == many.count, "Projection bounds never prune stored pages")
        check(try projections.directory(registration: account, isEligible: { _ in false }).entries.isEmpty, "Eligibility has no permissive default")
        let withdrawn = try projections.directory(registration: account, isEligible: { $0.references.allSatisfy { $0 != fact1 } })
        check(withdrawn.entries.isEmpty && withdrawn.omittedCount == 0, "Revoked support is excluded before directory counts")
        let corrected = try projections.directory(registration: account, isEligible: { $0.references.allSatisfy { $0 == changedFact } })
        check(corrected.entries.isEmpty, "A correction cannot reuse a page with an old exact snapshot")
        expectFailure("Zero-byte index accepted") { _ = try projections.directory(registration: account, maximumBytes: 0, isEligible: { _ in true }) }
        check(try ContextPageLimits.providerPayload(many[0], isEligible: { _ in false }) == nil, "Ineligible page never reaches a provider payload")
        check(try ContextPageLimits.providerPayload(many[0], isEligible: { _ in true }) != nil, "Eligible bounded page produces explicit payload")
        expectFailure("Provider silently truncated a page") { _ = try ContextPageLimits.providerPayload(many[0], maximumBytes: 1, isEligible: { _ in true }) }
        var large = sample("large", kind: .note); large.markdown = String(repeating: "\\", count: ContextPageLimits.maximumMarkdownBytes)
        let largeSaved = try projections.save(large, expectedRevision: nil)
        check(largeSaved.markdown == large.markdown, "Stored Markdown is preserved even when escaped provider bytes are larger")
        expectFailure("Oversized escaped provider payload accepted") { _ = try ContextPageLimits.providerPayload(largeSaved, isEligible: { _ in true }) }
        var tooLarge = sample("too-large"); tooLarge.markdown = String(repeating: "🍐", count: 6_001)
        expectFailure("UTF-8 body bound was counted as characters") { _ = try projections.save(tooLarge, expectedRevision: nil) }
        var invalid = sample("bad-title"); invalid.title = "  "
        expectFailure("Blank title accepted") { _ = try projections.save(invalid, expectedRevision: nil) }
        invalid = sample("bad-synopsis"); invalid.synopsis = String(repeating: "s", count: ContextPageLimits.maximumSynopsisBytes + 1)
        expectFailure("Oversized synopsis accepted") { _ = try projections.save(invalid, expectedRevision: nil) }
        invalid = sample("bad-refs", references: [fact1, fact1])
        expectFailure("Duplicate page snapshots accepted") { _ = try projections.save(invalid, expectedRevision: nil) }
        invalid = sample("empty-revision", references: [.init(kind: "memory", key: "a", revision: " ")])
        expectFailure("Empty evidence revision accepted") { _ = try projections.save(invalid, expectedRevision: nil) }
        let humanCalendar = try projections.save(sample("provider-exact-calendar-id", kind: .calendarPurpose), expectedRevision: nil)
        check(humanCalendar.kind == .calendarPurpose && humanCalendar.owner == .human, "Calendar purposes bind exact IDs, independently of labels")
        var rolling = many[0]
        for index in 0..<65 {
            rolling.markdown = "Fictional version \(index)."
            rolling = try projections.save(rolling, expectedRevision: rolling.revision, now: clock.addingTimeInterval(Double(index)))
        }
        let rollingLimit = rolling.owner == .generated ? ContextPageLimits.generatedVersionHistory : 66
        check(projections.history(id: rolling.id, registration: account).count == rollingLimit, "Only generated page history is trimmed, to its documented limit")
        check(ContextPageStore(container: projectionDB).history(id: rolling.id, registration: account) == projections.history(id: rolling.id, registration: account), "Kept history is unchanged after many edits and a reopen")

        for bad in [Data("not json".utf8), Data("{\"schemaVersion\":99,\"futurePayload\":[1,2]}".utf8), try bytes(["schemaVersion": 1, "pages": [object(try JSONEncoder().encode(original)), object(try JSONEncoder().encode(original))]]), Data("[]".utf8), Data("{\"schemaVersion\":null}".utf8), Data("{\"pages\":null}".utf8)] {
            let corruptDB = try container(), corruptRepo = LocalRecordRepository(container: corruptDB)
            try corruptRepo.write([ContextPageStore.recordKey: bad])
            let blocked = ContextPageStore(container: corruptDB)
            check(!blocked.isReadable && !blocked.canSave && blocked.pages(registration: account).isEmpty, "Corrupt/unsupported storage must fail closed")
            check(blocked.identityStatus(id: original.id, registration: account) == .unavailable && blocked.identityStatus(id: "missing", registration: other) == .unavailable, "Unreadable storage cannot claim any identity is missing")
            expectFailure("Corrupt record accepted a write") { _ = try blocked.save(sample("replacement"), expectedRevision: nil) }
            check(try saved(corruptRepo) == bad, "Corrupt and unsupported original bytes must be preserved")
        }
        let legacyDB = try container(), legacyRepo = LocalRecordRepository(container: legacyDB)
        let legacyData = try bytes(["pages": [object(try JSONEncoder().encode(original))], "legacyOptional": ["retained": true]])
        try legacyRepo.write([ContextPageStore.recordKey: legacyData])
        let legacy = ContextPageStore(container: legacyDB)
        check(legacy.isReadable && legacy.page(id: original.id, registration: account) == original, "Legacy page-only envelope remains readable")
        let legacyStored = try all(legacyDB)
        check(try legacyStored[ContextPageStore.indexKey] != nil && legacyStored["contextPages"] == legacyData && object(legacyStored[ContextPageStore.indexKey]!)["versions"] == nil, "A page-only record converts without inventing history and stays as the recovery original")
        check(try legacy.history(id: original.id, registration: account).count == 1 && all(legacyDB) == legacyStored, "Inspecting legacy history must not write")
        let legacyRevised = try legacy.save(edit, expectedRevision: original.revision, now: clock.addingTimeInterval(30))
        check(legacy.history(id: original.id, registration: account).map(\.page) == [original, legacyRevised], "First legacy edit captures its original version")
        check(try object(saved(legacyRepo)!)["legacyOptional"] != nil && legacyRepo.read("contextPages") == legacyData, "Legacy unknown additive fields survive edits; the old record is never rewritten")
        let legacyReferenceDB = try container(), legacyReferenceRepo = LocalRecordRepository(container: legacyReferenceDB)
        var oldReferencePage = try object(JSONEncoder().encode(original))
        var oldReferenceRows = oldReferencePage["references"] as! [[String: Any]]
        for index in oldReferenceRows.indices { oldReferenceRows[index].removeValue(forKey: "id") }
        oldReferencePage["references"] = oldReferenceRows
        try legacyReferenceRepo.write([ContextPageStore.recordKey: bytes(["pages": [oldReferencePage]])])
        check(ContextPageStore(container: legacyReferenceDB).page(id: original.id, registration: account) == original, "Legacy reference IDs are derived without losing exact identity/version")
        let emptyDB = try container(), emptyRepo = LocalRecordRepository(container: emptyDB)
        try emptyRepo.write([ContextPageStore.recordKey: Data("{}".utf8)])
        let emptyLegacy = ContextPageStore(container: emptyDB)
        check(emptyLegacy.isReadable && emptyLegacy.pages(registration: account).isEmpty, "Empty legacy envelope is supported")
        _ = try emptyLegacy.save(sample(), expectedRevision: nil)

        let opaqueSeedDB = try container(), opaqueInitial = ContextPageStore(container: opaqueSeedDB)
        let opaqueDB = try container(), opaqueRepo = LocalRecordRepository(container: opaqueDB)
        let opaquePage = try opaqueInitial.save(sample(references: [fact1]), expectedRevision: nil)
        _ = try opaqueInitial.saveCheckpoint(.init(registration: account, references: [fact1]), expectedRevision: nil)
        var opaqueObject = try object(saved(LocalRecordRepository(container: opaqueSeedDB))!)
        opaqueObject["futureRoot"] = ["keep": true, "number": 42]
        var opaquePages = opaqueObject["pages"] as! [[String: Any]]
        opaquePages[0]["futurePage"] = "keep this exact optional field"
        var opaqueReferences = opaquePages[0]["references"] as! [[String: Any]]
        opaqueReferences[0]["futureReference"] = ["keep": true]; opaquePages[0]["references"] = opaqueReferences
        opaqueObject["pages"] = opaquePages
        var opaqueVersions = opaqueObject["versions"] as! [[String: Any]]
        opaqueVersions[0]["futureVersion"] = "keep history"
        var opaqueHistoryPage = opaqueVersions[0]["page"] as! [String: Any]
        opaqueHistoryPage["futureHistoryPage"] = "keep prior page"
        opaqueVersions[0]["page"] = opaqueHistoryPage; opaqueObject["versions"] = opaqueVersions
        var opaqueCheckpoints = opaqueObject["checkpoints"] as! [[String: Any]]
        opaqueCheckpoints[0]["futureCheckpoint"] = "keep cursor"; opaqueObject["checkpoints"] = opaqueCheckpoints
        try opaqueRepo.write([ContextPageStore.recordKey: bytes(opaqueObject)])
        let opaque = ContextPageStore(container: opaqueDB)
        check(opaque.isReadable, "Unknown additive fields are compatible")
        check(try saved(opaqueRepo) == bytes(opaqueObject) && opaqueRepo.read(ContextPageStore.indexKey) != nil, "Conversion keeps every unknown field at every level")
        var opaqueEdit = opaquePage; opaqueEdit.markdown += "\nNew human information."
        _ = try opaque.save(opaqueEdit, expectedRevision: opaquePage.revision)
        let afterOpaque = try object(saved(opaqueRepo)!)
        let afterOpaquePage = (afterOpaque["pages"] as! [[String: Any]])[0]
        check(afterOpaque["futureRoot"] != nil && afterOpaquePage["futurePage"] as? String == "keep this exact optional field", "Root and current-page unknown fields survive ordinary writes")
        check(((afterOpaquePage["references"] as! [[String: Any]])[0])["futureReference"] != nil, "Reference additive fields survive ordinary writes")
        let afterOpaqueVersions = afterOpaque["versions"] as! [[String: Any]]
        check(afterOpaqueVersions[0]["futureVersion"] != nil && (afterOpaqueVersions[0]["page"] as! [String: Any])["futureHistoryPage"] != nil, "Prior immutable version retains unknown history fields")
        check((afterOpaque["checkpoints"] as! [[String: Any]])[0]["futureCheckpoint"] != nil, "Untouched checkpoint retains unknown metadata")

        let futureDB = try container(), futureRepo = LocalRecordRepository(container: futureDB)
        let futurePage = sample("future", kind: .init(rawValue: "futureKind"))
        let unknownOwner = sample("future-owner", owner: .init(rawValue: "futureOwner"))
        var futureKindRow = try object(JSONEncoder().encode(futurePage))
        futureKindRow["opaqueFutureKind"] = ["retained": true]
        var futureOwnerRow = try object(JSONEncoder().encode(unknownOwner))
        futureOwnerRow["opaqueFutureOwner"] = "Retain without exposing this content"
        let futureBytes = try bytes(["schemaVersion": 1, "pages": [futureKindRow, futureOwnerRow]])
        try futureRepo.write([ContextPageStore.recordKey: futureBytes])
        let future = ContextPageStore(container: futureDB)
        let futureStored = try all(futureDB)
        check(future.isReadable && future.pages(registration: account).isEmpty && future.page(id: futurePage.id, registration: account) == nil && future.page(id: unknownOwner.id, registration: account) == nil, "Unknown page kinds and ownership are excluded from readable projections")
        check(future.identityStatus(id: futurePage.id, registration: account) == .preserved, "An unknown kind reserves its exact stable ID")
        check(future.identityStatus(id: unknownOwner.id, registration: account) == .preserved, "An unknown owner reserves its exact supported-kind stable ID")
        check(future.identityStatus(id: futurePage.id, registration: other) == .missing && future.identityStatus(id: unknownOwner.id, registration: other) == .missing && future.identityStatus(id: sample("missing").id, registration: account) == .missing, "Preserved identities stay exact and account scoped")
        check(future.history(id: futurePage.id, registration: account).isEmpty && future.history(id: unknownOwner.id, registration: account).isEmpty, "Identity inspection does not expose unsupported history")
        check(try all(futureDB) == futureStored && futureStored["contextPages"] == futureBytes, "Inspecting preserved identities leaves original bytes exact")
        expectFailure("Unknown kind was editable") { _ = try future.save(futurePage, expectedRevision: futurePage.revision) }
        expectFailure("Unknown owner was overwritten by a create-only supported page") { _ = try future.save(sample("future-owner"), expectedRevision: nil) }
        expectFailure("Unknown owner was replaced with a supported owner") { _ = try future.save(sample("future-owner"), expectedRevision: unknownOwner.revision) }
        check(try all(futureDB) == futureStored, "Rejected replacement of a reserved identity preserves original bytes")
        var supportedSibling = try future.save(sample("supported"), expectedRevision: nil)
        let futureSaved = try object(saved(futureRepo)!)
        check((futureSaved["pages"] as! [[String: Any]]).count == 3, "Unknown future pages survive writing a supported sibling")
        check((futureSaved["versions"] as! [[String: Any]]).count == 3, "Legacy unknown pages retain their original version on first save")
        supportedSibling.markdown += "\nAn explicit fictional human edit."
        supportedSibling = try future.save(supportedSibling, expectedRevision: supportedSibling.revision)
        check(future.identityStatus(id: supportedSibling.id, registration: account) == .available, "A supported sibling remains available after an edit")
        let futureReopened = ContextPageStore(container: futureDB)
        check(futureReopened.identityStatus(id: futurePage.id, registration: account) == .preserved && futureReopened.identityStatus(id: unknownOwner.id, registration: account) == .preserved, "Preserved identities survive a supported sibling edit and reopen")
        let editedFutureRows = (try object(saved(futureRepo)!))["pages"] as! [[String: Any]]
        check(try bytes(editedFutureRows.first { $0["id"] as? String == futurePage.id }!) == bytes(futureKindRow) && bytes(editedFutureRows.first { $0["id"] as? String == unknownOwner.id }!) == bytes(futureOwnerRow), "Sibling edits preserve opaque page bodies and unknown fields exactly")
        try future.forget(id: supportedSibling.id, registration: account, expectedRevision: supportedSibling.revision)
        let futureAfterForget = try object(saved(futureRepo)!)
        check((futureAfterForget["pages"] as! [[String: Any]]).count == 2 && (futureAfterForget["versions"] as! [[String: Any]]).count == 2, "Forgetting a human sibling preserves unknown future pages and their lineages")
        check(future.identityStatus(id: supportedSibling.id, registration: account) == .missing && future.identityStatus(id: futurePage.id, registration: account) == .preserved && future.identityStatus(id: unknownOwner.id, registration: account) == .preserved, "Forgetting a supported sibling leaves reserved identities intact")
        let forgottenFutureRows = futureAfterForget["pages"] as! [[String: Any]]
        check(try bytes(forgottenFutureRows.first { $0["id"] as? String == futurePage.id }!) == bytes(futureKindRow) && bytes(forgottenFutureRows.first { $0["id"] as? String == unknownOwner.id }!) == bytes(futureOwnerRow), "Sibling Forget preserves opaque page bodies and unknown fields exactly")
        let lossyDB = try container(), lossyRepo = LocalRecordRepository(container: lossyDB)
        let lossy = Data("{\"futureNumeric\":1.234567890123456789012345678901234567890,\"pages\":[]}".utf8)
        try lossyRepo.write([ContextPageStore.recordKey: lossy])
        let lossyStore = ContextPageStore(container: lossyDB)
        check(lossyStore.isReadable, "Unknown data with an unrepresentable number is readable")
        _ = try lossyStore.save(sample(), expectedRevision: nil)
        check(try String(decoding: lossyRepo.read(ContextPageStore.rootKey)!, as: UTF8.self).contains("1.234567890123456789012345678901234567890") && lossyRepo.read("contextPages") == lossy, "A save that leaves the root alone keeps its opaque number text exact")
        let lossyPageDB = try container(), lossyPageRepo = LocalRecordRepository(container: lossyPageDB)
        let lossyRow = "{\"futureNumeric\":1.234567890123456789012345678901234567890," + String(decoding: try JSONEncoder().encode(original), as: UTF8.self).dropFirst()
        try lossyPageRepo.write([ContextPageStore.recordKey: Data(("{\"pages\":[" + lossyRow + "]}").utf8)])
        let lossyPages = ContextPageStore(container: lossyPageDB), lossyBefore = try all(lossyPageDB)
        check(lossyPages.page(id: original.id, registration: account) == original && lossyBefore[ContextPageStore.pageKey(original.id)] == Data(lossyRow.utf8), "A page row with an opaque number converts byte for byte")
        expectFailure("An opaque number was rounded while preserving unknown fields") { _ = try lossyPages.save(edit, expectedRevision: original.revision) }
        check(try all(lossyPageDB) == lossyBefore, "Unsupported lossless merge preserves every stored byte")
        _ = try lossyPages.save(sample("lossy-sibling", kind: .note), expectedRevision: nil)
        check(try lossyPageRepo.read(ContextPageStore.pageKey(original.id)) == Data(lossyRow.utf8), "Saving another page leaves the unrepresentable row untouched")

        let racingDB = try container(), racingRepo = LocalRecordRepository(container: racingDB)
        let racerA = ContextPageStore(container: racingDB), racerB = ContextPageStore(container: racingDB)
        let racerSaved = try racerA.save(sample("racer-a"), expectedRevision: nil)
        expectFailure("Second initially-empty store overwrote a newly created record") { _ = try racerB.save(sample("racer-b"), expectedRevision: nil) }
        check(ContextPageStore(container: racingDB).pages(registration: account) == [racerSaved], "Create race cannot overwrite another page")
        var externallyChanged = try object(racingRepo.read(ContextPageStore.indexKey)!)
        externallyChanged["futureOwnerToken"] = "external-update"; externallyChanged["revision"] = UUID().uuidString
        try racingRepo.write([ContextPageStore.indexKey: bytes(externallyChanged)])
        expectFailure("Stale writer lost an external additive field") { _ = try racerA.save(sample("racer-next"), expectedRevision: nil) }
        check((try object(racingRepo.read(ContextPageStore.indexKey)!))["futureOwnerToken"] as? String == "external-update", "Whole-store CAS preserves unrelated newer fields")
        check(racerA.reload(), "Explicit reload adopts the newer index")
        _ = try racerA.save(sample("racer-next"), expectedRevision: nil)
        check((try object(racingRepo.read(ContextPageStore.indexKey)!))["futureOwnerToken"] as? String == "external-update", "Unknown index fields survive later saves")
        check(racerA.reload(), "Reload before the stale Forget check")
        _ = try racerB.reload(); _ = try racerB.save(sample("racer-b"), expectedRevision: nil)
        let beforeStaleForget = try saved(racingRepo)
        expectFailure("Stale Forget removed another owner's newer record") { try racerA.forget(id: racerSaved.id, registration: account, expectedRevision: racerSaved.revision) }
        check(try saved(racingRepo) == beforeStaleForget, "Forget uses the same whole-record CAS as saves")
        let brokenLineageDB = try container(), brokenLineageRepo = LocalRecordRepository(container: brokenLineageDB)
        var brokenVersion = try object(JSONEncoder().encode(ContextPageVersion(page: original)))
        brokenVersion["parentRevision"] = original.revision.uuidString
        let brokenBytes = try bytes(["pages": [object(JSONEncoder().encode(original))], "versions": [brokenVersion]])
        try brokenLineageRepo.write([ContextPageStore.recordKey: brokenBytes])
        let broken = ContextPageStore(container: brokenLineageDB)
        check(!broken.isReadable && broken.history(id: original.id, registration: account).isEmpty, "Cyclic/invalid version lineage fails closed")
        expectFailure("Invalid lineage accepted a write") { _ = try broken.save(sample("replacement"), expectedRevision: nil) }
        check(try saved(brokenLineageRepo) == brokenBytes, "Invalid lineage bytes are preserved")
        check(try repository.read("paMemory") == nil, "Context pages never write canonical memory")

        // Generated pages keep their newest versions; human pages keep everything.
        let retentionDB = try container(), retention = ContextPageStore(container: retentionDB)
        var generated = try retention.save(sample("retained-generated", kind: .topic, owner: .generated), expectedRevision: nil, now: clock)
        var human = try retention.save(sample("retained-human"), expectedRevision: nil, now: clock)
        let firstGenerated = generated.revision
        for step in 1...24 {
            var nextGenerated = sample("retained-generated", kind: .topic, owner: .generated); nextGenerated.markdown += "\nRevision \(step)"
            generated = try retention.save(nextGenerated, expectedRevision: generated.revision, now: clock.addingTimeInterval(Double(step)))
            var nextHuman = sample("retained-human"); nextHuman.markdown += "\nRevision \(step)"
            human = try retention.save(nextHuman, expectedRevision: human.revision, now: clock.addingTimeInterval(Double(step)))
        }
        let generatedHistory = retention.history(id: generated.id, registration: account)
        check(generatedHistory.count == ContextPageLimits.generatedVersionHistory && generatedHistory.last?.page == generated && !generatedHistory.contains { $0.id == firstGenerated }, "Generated page history keeps only its newest versions")
        check(retention.history(id: human.id, registration: account).count == 25, "Human page history is never trimmed")
        let reopened = ContextPageStore(container: retentionDB)
        check(reopened.isReadable && reopened.history(id: generated.id, registration: account).count == ContextPageLimits.generatedVersionHistory, "A trimmed history reopens with its lineage accepted")
        expectFailure("Restore of a trimmed version succeeded") { _ = try reopened.restore(id: generated.id, registration: account, revision: firstGenerated, expectedRevision: generated.revision) }
        try storageChecks(check: check)
        print("PASS: \(checks) context-page checks; fictional in-memory storage only, no model/source/app operations")
    }

    /// Counts what each save hands to storage and can fail a chosen commit.
    final class Meter { var commits = 0, bytes = 0, failAt: Int? = nil }

    /// Storage in parts: bytes saved by a heartbeat-sized update, and one-time conversion with its failure paths.
    @MainActor static func storageChecks(check: (Bool, String) -> Void) throws {
        func container() throws -> ModelContainer { try ModelContainer(for: CachedDashboard.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)) }
        func metered(_ container: ModelContainer, _ meter: Meter) -> LocalRecordRepository {
            LocalRecordRepository(container: container, beforeCommit: { context in
                meter.commits += 1
                if meter.failAt == meter.commits { throw CocoaError(.fileWriteUnknown) }
                for row in context.insertedModelsArray + context.changedModelsArray { meter.bytes += (row as? CachedDashboard)?.data.count ?? 0 }
            })
        }
        func all(_ container: ModelContainer) throws -> [String: Data] {
            Dictionary(uniqueKeysWithValues: try ModelContext(container).fetch(FetchDescriptor<CachedDashboard>()).map { ($0.key, $0.data) })
        }
        /// What the earlier store wrote on every save: all pages, all kept versions and all checkpoints as one record.
        func singleRecord(_ store: ContextPageStore, _ account: String) throws -> Int {
            let pages = store.pages(registration: account)
            let value: [String: Any] = ["schemaVersion": 1,
                "pages": try pages.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) },
                "versions": try pages.flatMap { store.history(id: $0.id, registration: account) }.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) },
                "checkpoints": try [store.checkpoint(registration: account)].compactMap { $0 }.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }]
            return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).count
        }
        let clock = Date(timeIntervalSince1970: 2_000_000_000), account = "fictional-account-5d0c1f3a-7b2e-4c19"
        let facts = (0..<1200).map { ContextPageReference(kind: "memory", key: "fictional-fact-\(1000 + $0)-5d0c1f3a7b2e4c19a1b2c3d4", revision: "fictional-revision-\($0)-9f8e7d6c5b4a39281706f5e4d3c2b1a0") }
        func body(_ page: Int, _ step: Int) -> String { "# Fictional topic \(page)\n\n" + String(repeating: "Step \(step): a fictional sentence about an invented project, its people and its next decision. ", count: 40) }
        func page(_ index: Int, step: Int) -> ContextPage {
            var value = ContextPage(registration: account, kind: index < 20 ? .topic : .note, key: "fictional-page-\(index)", owner: index < 20 ? .generated : .human,
                                    title: "Fictional page \(index)", synopsis: "A fictional synopsis for page \(index).", markdown: body(index, step),
                                    references: Array(facts[(index * 40)..<(index * 40 + 24)]), created: clock)
            value.processedReferences = Array(facts[(index * 40)..<(index * 40 + 40)])
            return value
        }

        // Build 26 pages (20 generated at their 20-version limit, 6 human) through an unmetered store, then export them as the old single record.
        let buildDB = try container(), build = ContextPageStore(container: buildDB)
        var current = try build.saveBatch((0..<26).map { page($0, step: 0) }, checkpoint: .init(registration: account, references: facts), now: clock)
        for step in 1...21 {
            let changed = try build.saveBatch((0..<20).map { page($0, step: step) }, expectedRevisions: Dictionary(uniqueKeysWithValues: current.prefix(20).map { ($0.id, $0.revision) }), now: clock.addingTimeInterval(Double(step)))
            current = changed + current.suffix(6)
        }
        let buildParts = try all(buildDB), buildIndex = try JSONSerialization.jsonObject(with: buildParts[ContextPageStore.indexKey]!) as! [String: Any]
        func row(_ key: String) throws -> Any { try JSONSerialization.jsonObject(with: buildParts[key]!) }
        let oldBytes = try JSONSerialization.data(withJSONObject: ["schemaVersion": 1,
            "pages": try (buildIndex["pages"] as! [String]).map { try row(ContextPageStore.pageKey($0)) },
            "versions": try (buildIndex["versions"] as! [String]).map { try row(ContextPageStore.versionKey(UUID(uuidString: $0)!)) },
            "checkpoints": try (buildIndex["checkpoints"] as! [String]).map { try row(ContextPageStore.checkpointKey($0)) }] as [String: Any], options: [.sortedKeys])
        check((buildIndex["versions"] as! [String]).count == 20 * 20 + 6, "The fixture holds 20 kept versions of each generated page and one of each human page")

        // Convert it, then measure one heartbeat: 3 of the 26 pages and the checkpoint change.
        let db = try container(), plain = LocalRecordRepository(container: db), meter = Meter()
        try plain.write([ContextPageStore.recordKey: oldBytes])
        let store = ContextPageStore(container: db, repository: metered(db, meter))
        check(store.isReadable && store.error == nil && meter.commits == 2 && store.pages(registration: account) == build.pages(registration: account), "The old record converts in two commits and reads identically")
        check(try (0..<26).allSatisfy { store.history(id: current[$0].id, registration: account) == build.history(id: current[$0].id, registration: account) } && store.checkpoint(registration: account) == build.checkpoint(registration: account) && plain.read(ContextPageStore.recordKey) == oldBytes, "History and checkpoint convert identically; the old record is untouched")
        let conversionBytes = meter.bytes
        meter.bytes = 0; meter.commits = 0
        var checkpoint = store.checkpoint(registration: account)!
        var updatedFacts = facts
        for index in 0..<30 { updatedFacts[index] = ContextPageReference(kind: facts[index].kind, key: facts[index].key, revision: "fictional-corrected-\(index)") }
        let heartbeat = try store.saveBatch((0..<3).map { page($0, step: 99) }, expectedRevisions: Dictionary(uniqueKeysWithValues: current.prefix(3).map { ($0.id, $0.revision) }),
                                            checkpoint: .init(registration: account, references: updatedFacts), expectedCheckpointRevision: checkpoint.revision, now: clock.addingTimeInterval(100))
        let heartbeatBytes = meter.bytes, heartbeatSingle = try singleRecord(store, account)
        check(heartbeat.count == 3 && meter.commits == 1 && heartbeatSingle >= heartbeatBytes * 10, "A three-page heartbeat must save at least ten times fewer bytes")
        meter.bytes = 0
        var human = store.page(id: current[25].id, registration: account)!; human.markdown += "\nA fictional human clarification."
        _ = try store.save(human, expectedRevision: human.revision, now: clock.addingTimeInterval(200))
        let editBytes = meter.bytes, editSingle = try singleRecord(store, account)
        meter.bytes = 0
        checkpoint = store.checkpoint(registration: account)!
        _ = try store.saveCheckpoint(.init(registration: account, references: Array(updatedFacts.dropLast())), expectedRevision: checkpoint.revision, now: clock.addingTimeInterval(300))
        let quietBytes = meter.bytes, quietSingle = try singleRecord(store, account)
        check(editSingle >= editBytes * 10 && quietSingle >= quietBytes * 10, "A human edit and a checkpoint-only save are also at least ten times smaller")
        print("MEASURED context pages, 26 pages (old record \(oldBytes.count) bytes, checkpoint \(try JSONEncoder().encode(checkpoint).count) bytes): heartbeat updating 3 pages + checkpoint: single record \(heartbeatSingle) bytes, parts \(heartbeatBytes) bytes (\(heartbeatSingle / max(heartbeatBytes, 1))x less); one human edit: \(editSingle) vs \(editBytes) (\(editSingle / max(editBytes, 1))x); checkpoint-only save: \(quietSingle) vs \(quietBytes) (\(quietSingle / max(quietBytes, 1))x). One-time conversion wrote \(conversionBytes) bytes.")
        let silent = Meter(), reopened = ContextPageStore(container: db, repository: metered(db, silent))
        check(silent.commits == 0 && reopened.isReadable && reopened.pages(registration: account) == store.pages(registration: account) && reopened.history(id: current[0].id, registration: account) == store.history(id: current[0].id, registration: account) && reopened.checkpoint(registration: account) == store.checkpoint(registration: account), "A second launch reads the parts and converts nothing")
        check(try plain.read(ContextPageStore.recordKey) == oldBytes, "An older copy of 3PO still finds its record exactly as it was at conversion")
        check(try reopened.history(id: current[0].id, registration: account).count == ContextPageLimits.generatedVersionHistory && all(db).keys.filter { $0.hasPrefix("contextPages.chunked.version.") }.count == 20 * 20 + 6 + 1, "Trimmed versions are removed from storage; human history grows")

        // A failure at either conversion step leaves the old record the source of truth; the next save or launch converts.
        for failingCommit in [1, 2] {
            let failedDB = try container(), failing = Meter(); failing.failAt = failingCommit
            try LocalRecordRepository(container: failedDB).write([ContextPageStore.recordKey: oldBytes])
            let failed = ContextPageStore(container: failedDB, repository: metered(failedDB, failing))
            let after = try all(failedDB)
            check(failed.isReadable && failed.pages(registration: account) == build.pages(registration: account) && after[ContextPageStore.indexKey] == nil && after[ContextPageStore.recordKey] == oldBytes, "A failed conversion keeps the old record intact, readable and still the source of truth")
            check((after.count == 1) == (failingCommit == 1), "Only the switch-over step can leave unread parts behind")
            var edit = failed.page(id: current[25].id, registration: account)!; edit.markdown += "\nSaved after a retried conversion."
            let saved = try failed.save(edit, expectedRevision: edit.revision)
            let later = ContextPageStore(container: failedDB)
            check(try later.page(id: saved.id, registration: account) == saved && later.history(id: saved.id, registration: account).count == 2 && all(failedDB)[ContextPageStore.recordKey] == oldBytes, "The next save converts first, then saves into the parts")
            let stuckDB = try container(), stuck = Meter(); stuck.failAt = failingCommit
            try LocalRecordRepository(container: stuckDB).write([ContextPageStore.recordKey: oldBytes])
            _ = ContextPageStore(container: stuckDB, repository: metered(stuckDB, stuck))
            let relaunched = ContextPageStore(container: stuckDB)
            check(try relaunched.isReadable && all(stuckDB)[ContextPageStore.indexKey] != nil && relaunched.history(id: current[0].id, registration: account) == build.history(id: current[0].id, registration: account), "The next launch converts the untouched old record")
        }

        // A missing or mismatched part fails closed and nothing is rewritten.
        let brokenDB = try container(), brokenRepo = LocalRecordRepository(container: brokenDB)
        try brokenRepo.write([ContextPageStore.recordKey: oldBytes]); _ = ContextPageStore(container: brokenDB)
        try brokenRepo.write([:], removing: [ContextPageStore.versionKey(current[0].revision)])
        let brokenBefore = try all(brokenDB), broken = ContextPageStore(container: brokenDB)
        check(try !broken.isReadable && !broken.canSave && broken.pages(registration: account).isEmpty && all(brokenDB) == brokenBefore, "A missing part fails closed, without falling back to the old record or writing")
    }
}
