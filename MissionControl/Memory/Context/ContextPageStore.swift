import CryptoKit
import Foundation
import Observation
import SwiftData

/// Additive records, separate from paMemory. Reading these local pages does not validate
/// source permission; consumers must do that before use.
///
/// Saved in parts so that changing one page does not rewrite every page and its history:
/// an index (ordered page, version and checkpoint identities), the root fields, and one
/// record per current page, per kept version and per checkpoint. Every save rewrites the
/// index with a fresh revision and compares its previous bytes, which protects two store
/// instances exactly as the earlier whole-record comparison did. The earlier single
/// "contextPages" record is converted once and then left untouched: it is the recovery
/// original and what an older copy of 3PO would still read.
@MainActor @Observable final class ContextPageStore {
    /// The earlier single record.
    static let recordKey = "contextPages"
    static let indexKey = "contextPages.chunked.index"
    static let rootKey = "contextPages.chunked.root"
    static func pageKey(_ id: String) -> String { "contextPages.chunked.page." + digest(id) }
    static func versionKey(_ id: UUID) -> String { "contextPages.chunked.version." + id.uuidString }
    static func checkpointKey(_ id: String) -> String { "contextPages.chunked.checkpoint." + digest(id) }
    /// Page identities can be thousands of bytes; the exact identity stays in the index and in the record.
    private static func digest(_ id: String) -> String { SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined() }
    private(set) var error: String?
    private(set) var isReadable = false
    private(set) var revision = UUID()
    var canSave: Bool { isReadable && repository != nil }
    @ObservationIgnored private let repository: LocalRecordRepository?
    /// Exactly what storage holds, as this store last read or wrote it.
    @ObservationIgnored private var loadedIndex: Data?
    @ObservationIgnored private var parts: [String: Data] = [:]
    /// The earlier single record, read successfully but not yet converted.
    @ObservationIgnored private var legacy: Data?
    private var state = ContextPageEnvelope()

    init(container: ModelContainer?, repository: LocalRecordRepository? = nil) {
        self.repository = repository ?? container.map { LocalRecordRepository(container: $0) }
        reload()
    }

    /// Explicitly adopt another owner's latest data; a failed CAS never silently reloads an editor.
    @discardableResult func reload() -> Bool {
        do {
            guard let repository else { throw ContextPageFailure.unavailable }
            var next = ContextPageEnvelope(), index: Data?, saved: [String: Data] = [:], old: Data?
            if let bytes = try repository.read(Self.indexKey) {
                let decoded = try JSONDecoder().decode(Index.self, from: bytes)
                guard decoded.version == 1 else { throw ContextPageFailure.unsupportedSchema(decoded.version) }
                let keys = Self.keys(decoded)
                guard Set(keys).count == keys.count else { throw ContextPageFailure.corrupt }
                saved = try repository.readAll(keys)
                next = try Self.assemble(decoded, parts: saved); index = bytes
            } else if let bytes = try repository.read(Self.recordKey) {
                next = try JSONDecoder().decode(ContextPageEnvelope.self, from: bytes); old = bytes
            }
            try Self.validate(next)
            state = next; loadedIndex = index; parts = saved; legacy = old; isReadable = true; error = nil; revision = UUID()
            // A failed conversion keeps the old record as the source of truth; it is tried again before the next save.
            try? convert(now: .now)
            return true
        } catch {
            state = ContextPageEnvelope(); isReadable = false
            self.error = Self.message(error)
            return false
        }
    }

    /// Complete saved list. Bounds apply only to explicit provider/directory projections.
    func pages(registration: String) -> [ContextPage] {
        guard isReadable else { return [] }
        return state.pages.filter { $0.registration == registration && $0.isSupported }.sorted { $0.id < $1.id }
    }
    func page(id: String, registration: String) -> ContextPage? {
        pages(registration: registration).first { $0.id == id }
    }
    /// Inspect identity availability without returning unsupported page content.
    func identityStatus(id: String, registration: String) -> ContextPageIdentityStatus {
        guard isReadable else { return .unavailable }
        guard let page = state.pages.first(where: { $0.id == id && $0.registration == registration }) else { return .missing }
        return page.isSupported ? .available : .preserved
    }
    func history(id: String, registration: String) -> [ContextPageVersion] {
        guard let current = page(id: id, registration: registration) else { return [] }
        return state.versions?.filter { $0.page.id == id && $0.page.registration == registration } ?? [.init(page: current)]
    }
    func checkpoint(registration: String) -> ContextPageCheckpoint? {
        guard isReadable else { return nil }
        return state.checkpoints.first { $0.registration == registration }
    }

    func changes(registration: String, currentReferences: [ContextPageReference]) throws -> ContextPageChanges {
        guard isReadable else { throw ContextPageFailure.unavailable }
        try Self.validateRegistration(registration)
        let current = try Self.canonicalReferences(currentReferences)
        let prior = try Self.canonicalReferences(checkpoint(registration: registration)?.references ?? [])
        let old = Dictionary(uniqueKeysWithValues: prior.map { ($0.id, $0) })
        let new = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        return ContextPageChanges(
            added: current.filter { old[$0.id] == nil },
            changed: current.compactMap { value in
                guard let previous = old[value.id], previous.revision != value.revision else { return nil }
                return .init(previous: previous, current: value)
            },
            removed: prior.filter { new[$0.id] == nil },
            unchangedCount: current.filter { old[$0.id] == $0 }.count)
    }

    @discardableResult func save(_ candidate: ContextPage, expectedRevision: UUID?, now: Date = .now) throws -> ContextPage {
        try saveBatch([candidate], expectedRevisions: expectedRevision.map { [candidate.id: $0] } ?? [:], now: now)[0]
    }

    /// Missing expected page/checkpoint revisions mean create-only. The checkpoint is acknowledged
    /// only if all page versions commit. Empty page batches may explicitly acknowledge a quiet cycle.
    @discardableResult func saveBatch(_ candidates: [ContextPage], expectedRevisions: [String: UUID] = [:],
                                     checkpoint candidateCheckpoint: ContextPageCheckpoint? = nil,
                                     expectedCheckpointRevision: UUID? = nil, now: Date = .now) throws -> [ContextPage] {
        do {
            guard canSave else { throw ContextPageFailure.unavailable }
            guard now.timeIntervalSinceReferenceDate.isFinite else { throw ContextPageFailure.invalid("date") }
            let ids = Set(candidates.map(\.id))
            guard ids.count == candidates.count, Set(expectedRevisions.keys).isSubset(of: ids),
                  candidateCheckpoint != nil || expectedCheckpointRevision == nil else { throw ContextPageFailure.invalid("batch") }
            if let candidateCheckpoint {
                guard candidates.allSatisfy({ $0.registration == candidateCheckpoint.registration }) else { throw ContextPageFailure.invalid("checkpoint account") }
            }
            guard !candidates.isEmpty || candidateCheckpoint != nil else { return [] }
            var next = state
            var versions = next.versions ?? next.pages.map { ContextPageVersion(page: $0) }
            var saved: [ContextPage] = []
            for candidate in candidates {
                try Self.validatePage(candidate)
                guard candidate.isSupported else { throw ContextPageFailure.unsupportedPage }
                let current = next.pages.first { $0.id == candidate.id }
                guard current?.revision == expectedRevisions[candidate.id] else { throw ContextPageFailure.stalePage }
                if let current, !current.isSupported { throw ContextPageFailure.unsupportedPage }
                var value = candidate
                value.revision = UUID(); value.created = current?.created ?? now; value.updated = now
                value.references = try Self.canonicalReferences(candidate.references)
                if let processed = candidate.processedReferences { value.processedReferences = try Self.canonicalReferences(processed) }
                versions.append(.init(page: value, parentRevision: current?.revision))
                if let index = next.pages.firstIndex(where: { $0.id == value.id }) { next.pages[index] = value }
                else { next.pages.append(value) }
                saved.append(value)
            }
            next.versions = versions
            if var value = candidateCheckpoint {
                try Self.validateCheckpoint(value)
                let current = next.checkpoints.first { $0.registration == value.registration }
                guard current?.revision == expectedCheckpointRevision else { throw ContextPageFailure.staleCheckpoint }
                value.revision = UUID(); value.updated = now
                value.references = try Self.canonicalReferences(value.references)
                if let index = next.checkpoints.firstIndex(where: { $0.id == value.id }) { next.checkpoints[index] = value }
                else { next.checkpoints.append(value) }
            }
            try commit(next, now: now)
            return saved
        } catch { self.error = Self.message(error); throw error }
    }

    @discardableResult func saveCheckpoint(_ candidate: ContextPageCheckpoint, expectedRevision: UUID?, now: Date = .now) throws -> ContextPageCheckpoint {
        _ = try saveBatch([], checkpoint: candidate, expectedCheckpointRevision: expectedRevision, now: now)
        return checkpoint(registration: candidate.registration)!
    }

    /// Restoring text does not restore permission or a canonical fact, acknowledge changes, or replay actions.
    @discardableResult func restore(id: String, registration: String, revision targetRevision: UUID,
                                    expectedRevision: UUID, now: Date = .now) throws -> ContextPage {
        do {
            guard canSave else { throw ContextPageFailure.unavailable }
            guard let current = page(id: id, registration: registration), current.revision == expectedRevision else { throw ContextPageFailure.stalePage }
            guard let target = history(id: id, registration: registration).first(where: { $0.id == targetRevision }) else { throw ContextPageFailure.missingVersion }
            guard target.page.isSupported else { throw ContextPageFailure.unsupportedPage }
            var next = state
            var value = target.page
            value.revision = UUID(); value.created = current.created; value.updated = now
            try Self.validatePage(value)
            var versions = next.versions ?? next.pages.map { ContextPageVersion(page: $0) }
            versions.append(.init(page: value, parentRevision: current.revision, restoredFrom: targetRevision))
            next.versions = versions
            next.pages[next.pages.firstIndex(where: { $0.id == id })!] = value
            try commit(next, now: now)
            return value
        } catch { self.error = Self.message(error); throw error }
    }

    /// Explicit human Forget removes this page and its entire lineage. Generated projections must
    /// instead follow current canonical facts/permissions; deleting a projection cannot forget its sources.
    func forget(id: String, registration: String, expectedRevision: UUID, now: Date = .now) throws {
        do {
            guard canSave else { throw ContextPageFailure.unavailable }
            guard let current = page(id: id, registration: registration), current.revision == expectedRevision else { throw ContextPageFailure.stalePage }
            guard current.owner == .human else { throw ContextPageFailure.unsupportedPage }
            guard now.timeIntervalSinceReferenceDate.isFinite else { throw ContextPageFailure.invalid("date") }
            var next = state
            next.pages.removeAll { $0.id == current.id && $0.registration == registration }
            next.versions = next.versions?.filter { $0.page.id != current.id || $0.page.registration != registration }
            try commit(next, now: now)
        } catch { self.error = Self.message(error); throw error }
    }

    /// An omitted count is explicit; no saved page is pruned to fit this provider index.
    /// Eligibility must check each page's exact current references for this consumer's purpose.
    func directory(registration: String, maximumBytes: Int = ContextPageLimits.maximumDirectoryBytes,
                   isEligible: (ContextPage) -> Bool) throws -> ContextPageDirectory {
        guard isReadable else { throw ContextPageFailure.unavailable }
        let eligible = pages(registration: registration).filter(isEligible)
        var entries: [ContextPageDirectoryEntry] = []
        guard maximumBytes >= 0, try ContextPageDirectory(entries: [], omittedCount: eligible.count).encoded().count <= maximumBytes else {
            throw ContextPageFailure.payloadTooLarge
        }
        for page in eligible {
            let candidate = entries + [.init(page)]
            let output = ContextPageDirectory(entries: candidate, omittedCount: eligible.count - candidate.count)
            if try output.encoded().count <= maximumBytes { entries = candidate }
        }
        return ContextPageDirectory(entries: entries, omittedCount: eligible.count - entries.count)
    }

    private func commit(_ candidate: ContextPageEnvelope, now: Date) throws {
        guard let repository else { throw ContextPageFailure.unavailable }
        var next = candidate
        next.versions = next.versions.map(ContextPageLimits.retained)
        try Self.validate(next)
        try convert(now: now)
        // Only parts whose content changed are encoded and written; unknown saved fields are kept per part.
        var values: [String: Data] = [:], nextParts: [String: Data] = [:]
        func part<Value: Encodable & Equatable>(_ key: String, _ value: Value, unchangedFrom old: Value?) throws {
            if let bytes = parts[key], old == value { nextParts[key] = bytes; return }
            let bytes = try LocalRecordCoding.preservingUnknown(value, original: parts[key])
            values[key] = bytes; nextParts[key] = bytes
        }
        let oldPages = Dictionary(state.pages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let oldVersions = Dictionary((state.versions ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let oldCheckpoints = Dictionary(state.checkpoints.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        try part(Self.rootKey, Root(schemaVersion: next.schemaVersion), unchangedFrom: Root(schemaVersion: state.schemaVersion))
        for page in next.pages { try part(Self.pageKey(page.id), page, unchangedFrom: oldPages[page.id]) }
        for version in next.versions ?? [] { try part(Self.versionKey(version.id), version, unchangedFrom: oldVersions[version.id]) }
        for checkpoint in next.checkpoints { try part(Self.checkpointKey(checkpoint.id), checkpoint, unchangedFrom: oldCheckpoints[checkpoint.id]) }
        let index = try LocalRecordCoding.preservingUnknown(Index(pages: next.pages.map(\.id), versions: next.versions?.map(\.id), checkpoints: next.checkpoints.map(\.id)), original: loadedIndex)
        values[Self.indexKey] = index
        var expected = [Self.indexKey: LocalRecordVersion(loadedIndex)]
        if loadedIndex == nil { expected[Self.recordKey] = .missing }
        try repository.write(values, removing: Set(parts.keys).subtracting(nextParts.keys), now: now, expected: expected)
        state = next; loadedIndex = index; parts = nextParts; revision = UUID(); error = nil
    }

    /// One-time conversion of the earlier single record. Its rows are copied byte for byte
    /// (nothing is re-encoded, so unknown fields and numbers stay exact), written and read
    /// back while the old record is still the only source of truth. The index that switches
    /// to them is saved only if they decode to exactly the old pages, history and checkpoints
    /// and neither they nor the old record changed meanwhile. The old record is never rewritten.
    private func convert(now: Date) throws {
        guard let repository, let legacy else { return }
        let bytes = [UInt8](legacy), members = try RawJSON.members(bytes), arrays = ["pages", "versions", "checkpoints"]
        guard Set(members.map(\.key)).count == members.count else { throw ContextPageFailure.corrupt }
        func rows(_ name: String) throws -> [Data] {
            guard let member = members.first(where: { $0.key == name }) else { return [] }
            return try RawJSON.elements(bytes, member.value).map { Data(bytes[$0]) }
        }
        let pageRows = try rows("pages"), versionRows = state.versions == nil ? nil : try rows("versions"), checkpointRows = try rows("checkpoints")
        guard pageRows.count == state.pages.count, versionRows?.count == state.versions?.count, checkpointRows.count == state.checkpoints.count else { throw ContextPageFailure.corrupt }
        let index = Index(pages: state.pages.map(\.id), versions: state.versions?.map(\.id), checkpoints: state.checkpoints.map(\.id))
        var root = Data("{".utf8)
        for (offset, member) in members.filter({ !arrays.contains($0.key) }).enumerated() { if offset > 0 { root.append(44) }; root.append(contentsOf: bytes[member.pair]) }
        root.append(125)
        var values = [Self.rootKey: root]
        for (id, row) in zip(index.pages, pageRows) { values[Self.pageKey(id)] = row }
        for (id, row) in zip(index.versions ?? [], versionRows ?? []) { values[Self.versionKey(id)] = row }
        for (id, row) in zip(index.checkpoints, checkpointRows) { values[Self.checkpointKey(id)] = row }
        let unchanged: [String: LocalRecordVersion] = [Self.indexKey: .missing, Self.recordKey: .bytes(legacy)]
        // Parts without an index are never read, so any left by an earlier failed attempt are replaced here.
        try repository.write(values, now: now, expected: unchanged)
        let stored = try repository.readAll(Array(values.keys))
        let readBack = try Self.assemble(index, parts: stored)
        guard stored == values, readBack.schemaVersion == state.schemaVersion, readBack.pages == state.pages, readBack.versions == state.versions,
              readBack.checkpoints == state.checkpoints else { throw ContextPageFailure.corrupt }
        // Every saved field, known or not, must also be present: compare the parts with the old record as plain JSON.
        func object(_ data: Data) throws -> Any { try JSONSerialization.jsonObject(with: data) }
        guard var original = try object(legacy) as? [String: Any], var copied = try object(stored[Self.rootKey]!) as? [String: Any] else { throw ContextPageFailure.corrupt }
        if state.versions == nil { original.removeValue(forKey: "versions") }
        if original["pages"] != nil { copied["pages"] = try index.pages.map { try object(stored[Self.pageKey($0)]!) } }
        if let versions = index.versions { copied["versions"] = try versions.map { try object(stored[Self.versionKey($0)]!) } }
        if original["checkpoints"] != nil { copied["checkpoints"] = try index.checkpoints.map { try object(stored[Self.checkpointKey($0)]!) } }
        guard (copied as NSDictionary).isEqual(original) else { throw ContextPageFailure.corrupt }
        let indexBytes = try JSONEncoder().encode(index)
        try repository.write([Self.indexKey: indexBytes], now: now, expected: unchanged.merging(values.mapValues { LocalRecordVersion.bytes($0) }) { first, _ in first })
        loadedIndex = indexBytes; parts = values; self.legacy = nil
    }

    private static func keys(_ index: Index) -> [String] {
        [rootKey] + index.pages.map(pageKey) + (index.versions ?? []).map(versionKey) + index.checkpoints.map(checkpointKey)
    }
    /// Every listed part must exist and carry the exact identity the index names.
    private static func assemble(_ index: Index, parts: [String: Data]) throws -> ContextPageEnvelope {
        func decode<Value: Decodable>(_ key: String) throws -> Value {
            guard let data = parts[key] else { throw ContextPageFailure.corrupt }
            return try JSONDecoder().decode(Value.self, from: data)
        }
        var result = ContextPageEnvelope()
        result.schemaVersion = try (decode(rootKey) as Root).schemaVersion
        result.pages = try index.pages.map { id in
            let page: ContextPage = try decode(pageKey(id))
            guard page.id == id else { throw ContextPageFailure.corrupt }
            return page
        }
        result.versions = try index.versions?.map { id in
            let version: ContextPageVersion = try decode(versionKey(id))
            guard version.id == id else { throw ContextPageFailure.corrupt }
            return version
        }
        result.checkpoints = try index.checkpoints.map { id in
            let checkpoint: ContextPageCheckpoint = try decode(checkpointKey(id))
            guard checkpoint.id == id else { throw ContextPageFailure.corrupt }
            return checkpoint
        }
        return result
    }

    private static func validate(_ envelope: ContextPageEnvelope) throws {
        guard envelope.schemaVersion == 1 else { throw ContextPageFailure.unsupportedSchema(envelope.schemaVersion) }
        guard Set(envelope.pages.map(\.id)).count == envelope.pages.count,
              Set(envelope.checkpoints.map(\.id)).count == envelope.checkpoints.count else { throw ContextPageFailure.corrupt }
        for page in envelope.pages { try validatePage(page) }
        for checkpoint in envelope.checkpoints { try validateCheckpoint(checkpoint) }
        guard let versions = envelope.versions else { return } // Legacy page-only records gain their initial history on first save.
        guard Set(versions.map(\.id)).count == versions.count else { throw ContextPageFailure.corrupt }
        var prior: [UUID: ContextPageVersion] = [:]
        var latest: [String: ContextPageVersion] = [:]
        let pages = Dictionary(uniqueKeysWithValues: envelope.pages.map { ($0.id, $0) })
        for version in versions {
            try validatePage(version.page)
            guard version.id == version.page.revision, pages[version.page.id] != nil else { throw ContextPageFailure.corrupt }
            // Retention may drop a generated page's oldest versions, so the first kept
            // version can name a parent (or restore source) that is no longer stored.
            guard version.parentRevision != version.id else { throw ContextPageFailure.corrupt }
            if let previous = latest[version.page.id] {
                guard version.parentRevision == previous.id else { throw ContextPageFailure.corrupt }
            } else if let parent = version.parentRevision, prior[parent] != nil { throw ContextPageFailure.corrupt }
            if let restored = version.restoredFrom, let source = prior[restored], source.page.id != version.page.id { throw ContextPageFailure.corrupt }
            prior[version.id] = version; latest[version.page.id] = version
        }
        for page in envelope.pages { guard latest[page.id]?.page == page else { throw ContextPageFailure.corrupt } }
    }
    private static func validatePage(_ page: ContextPage) throws {
        try validateRegistration(page.registration)
        guard validText(page.kind.rawValue, maximumBytes: 128), validText(page.owner.rawValue, maximumBytes: 128),
              validText(page.key, maximumBytes: 2_000), page.id == ContextPage.stableID(registration: page.registration, kind: page.kind, key: page.key),
              validText(page.title, maximumBytes: ContextPageLimits.maximumTitleBytes),
              page.synopsis.utf8.count <= ContextPageLimits.maximumSynopsisBytes,
              page.markdown.utf8.count <= ContextPageLimits.maximumMarkdownBytes,
              page.references.count <= ContextPageLimits.maximumPageReferences,
              page.created.timeIntervalSinceReferenceDate.isFinite, page.updated.timeIntervalSinceReferenceDate.isFinite else {
            throw ContextPageFailure.invalid("page")
        }
        _ = try canonicalReferences(page.references)
        if let processed = page.processedReferences {
            guard processed.count <= 4096 else { throw ContextPageFailure.invalid("page progress") }
            _ = try canonicalReferences(processed)
        }
        if let quotes = page.evidenceQuotes {
            let ids = Set(page.references.map(\.id))
            guard quotes.count <= 32, quotes.allSatisfy({ ids.contains($0.referenceID) && (1...500).contains($0.quote.count) }) else { throw ContextPageFailure.invalid("page evidence") }
        }
    }
    private static func validateCheckpoint(_ value: ContextPageCheckpoint) throws {
        try validateRegistration(value.registration)
        guard value.id == ContextPageCheckpoint.stableID(registration: value.registration), value.updated.timeIntervalSinceReferenceDate.isFinite else {
            throw ContextPageFailure.invalid("checkpoint")
        }
        _ = try canonicalReferences(value.references)
    }
    private static func validateRegistration(_ registration: String) throws {
        guard validText(registration, maximumBytes: 2_000) else { throw ContextPageFailure.invalid("registration") }
    }
    private static func validText(_ value: String, maximumBytes: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= maximumBytes && !value.contains("\0")
    }
    private static func canonicalReferences(_ references: [ContextPageReference]) throws -> [ContextPageReference] {
        guard Set(references.map(\.id)).count == references.count else { throw ContextPageFailure.invalid("duplicate reference") }
        for value in references {
            guard validText(value.kind, maximumBytes: 128), validText(value.key, maximumBytes: 4_000),
                  validText(value.revision, maximumBytes: 4_000), value.id == ContextPageReference.stableID(kind: value.kind, key: value.key) else {
                throw ContextPageFailure.invalid("reference")
            }
        }
        return references.sorted { $0.id < $1.id }
    }
    private static func message(_ error: Error) -> String {
        (error as? ContextPageFailure)?.errorDescription ?? (error as? LocalRecordFailure)?.errorDescription ?? ContextPageFailure.corrupt.errorDescription!
    }
}

/// Saved order of every part. A fresh revision on each save makes the index the compare-and-swap token.
private struct Index: Codable {
    var version = 1
    var revision = UUID()
    var pages: [String]
    /// Nil while a converted page-only record has not yet gained its history.
    var versions: [UUID]?
    var checkpoints: [String]
}
/// Root fields of the earlier single record, other than its three arrays.
private struct Root: Codable, Equatable {
    var schemaVersion = 1
    private enum CodingKeys: String, CodingKey { case schemaVersion }
    init(schemaVersion: Int = 1) { self.schemaVersion = schemaVersion }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = values.contains(.schemaVersion) ? try values.decode(Int.self, forKey: .schemaVersion) : 1
    }
}

/// Byte ranges inside JSON that Foundation has already accepted, so rows can be copied without re-encoding.
private struct RawJSON {
    let bytes: [UInt8]
    var index = 0
    private mutating func space() { while index < bytes.count, [9, 10, 13, 32].contains(bytes[index]) { index += 1 } }
    private mutating func expect(_ byte: UInt8) throws {
        space()
        guard index < bytes.count, bytes[index] == byte else { throw ContextPageFailure.corrupt }
        index += 1
    }
    private mutating func string() throws -> Range<Int> {
        space()
        let start = index
        try expect(34)
        while index < bytes.count {
            if bytes[index] == 92 { index += 2; continue }
            if bytes[index] == 34 { index += 1; return start..<index }
            index += 1
        }
        throw ContextPageFailure.corrupt
    }
    private mutating func value() throws -> Range<Int> {
        space()
        let start = index
        guard index < bytes.count else { throw ContextPageFailure.corrupt }
        switch bytes[index] {
        case 34: _ = try string()
        case 123, 91:
            var depth = 0
            repeat {
                guard index < bytes.count else { throw ContextPageFailure.corrupt }
                let byte = bytes[index]
                if byte == 34 { _ = try string(); continue }
                if byte == 123 || byte == 91 { depth += 1 } else if byte == 125 || byte == 93 { depth -= 1 }
                index += 1
            } while depth > 0
        default: while index < bytes.count, ![9, 10, 13, 32, 44, 93, 125].contains(bytes[index]) { index += 1 }
        }
        guard index > start else { throw ContextPageFailure.corrupt }
        return start..<index
    }
    private mutating func more(closing: UInt8) throws -> Bool {
        space()
        if index < bytes.count, bytes[index] == closing { index += 1; return false }
        try expect(44)
        return true
    }
    /// Members of the top-level object: decoded key, the whole `"key":value` range and the value range.
    static func members(_ bytes: [UInt8]) throws -> [(key: String, pair: Range<Int>, value: Range<Int>)] {
        var scanner = RawJSON(bytes: bytes), result: [(key: String, pair: Range<Int>, value: Range<Int>)] = []
        try scanner.expect(123); scanner.space()
        if scanner.index < bytes.count, bytes[scanner.index] == 125 { return result }
        repeat {
            let name = try scanner.string()
            try scanner.expect(58)
            let value = try scanner.value()
            result.append((try JSONDecoder().decode(String.self, from: Data(bytes[name])), name.lowerBound..<value.upperBound, value))
        } while try scanner.more(closing: 125)
        return result
    }
    /// Elements of the array occupying `range`.
    static func elements(_ bytes: [UInt8], _ range: Range<Int>) throws -> [Range<Int>] {
        var scanner = RawJSON(bytes: Array(bytes[range])), result: [Range<Int>] = []
        try scanner.expect(91); scanner.space()
        if scanner.index < scanner.bytes.count, scanner.bytes[scanner.index] == 93 { return result }
        repeat {
            let value = try scanner.value()
            result.append(range.lowerBound + value.lowerBound..<range.lowerBound + value.upperBound)
        } while try scanner.more(closing: 93)
        return result
    }
}

private struct ContextPageEnvelope: Codable {
    var schemaVersion = 1
    var pages: [ContextPage] = []
    var versions: [ContextPageVersion]? = nil
    var checkpoints: [ContextPageCheckpoint] = []
    private enum CodingKeys: String, CodingKey { case schemaVersion, pages, versions, checkpoints }
    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = values.contains(.schemaVersion) ? try values.decode(Int.self, forKey: .schemaVersion) : 1
        pages = values.contains(.pages) ? try values.decode([ContextPage].self, forKey: .pages) : []
        versions = try values.decodeIfPresent([ContextPageVersion].self, forKey: .versions)
        checkpoints = values.contains(.checkpoints) ? try values.decode([ContextPageCheckpoint].self, forKey: .checkpoints) : []
    }
}
