import Foundation
import Observation
import SwiftData

/// Numeric/category metadata only: no prompts, replies, sources, credentials or error bodies.
///
/// Saved as one small index plus one record per clock hour, so a call rewrites its own
/// hour instead of the whole 30-day history. The earlier single "paAIUsage" record is
/// converted once and then left untouched: it is the recovery original and what an
/// older copy of 3PO would still read.
@MainActor @Observable final class AIUsageStore {
    static let legacyKey = "paAIUsage"
    static let indexKey = "paAIUsage.chunked.index"
    static func hourKey(_ hour: Int) -> String { "paAIUsage.chunked.hour." + String(hour) }
    /// Whole hours since 1970. Callers pass validated (finite) dates only.
    static func hour(_ date: Date) -> Int { Int(max(-1e9, min(1e9, (date.timeIntervalSince1970 / 3600).rounded(.down)))) }

    /// A fresh revision on every save makes the index the compare-and-swap token for all parts.
    private struct Index: Codable {
        var version = 1
        var revision = UUID()
        var trackingStarted: Date
        var truncatedBefore: Date?
        var hours: [Int]
    }
    private struct Legacy { var bytes: Data; var state: AIUsageState }

    private(set) var state = AIUsageState()
    private(set) var error: String?
    @ObservationIgnored private let repository: LocalRecordRepository?
    @ObservationIgnored private var writable = true
    /// Exactly what storage holds, as this store last read or wrote it.
    @ObservationIgnored private var savedIndex: Data?
    @ObservationIgnored private var savedHours: [Int: [AIUsageRecord]] = [:]
    /// The old single record, read successfully but not yet converted.
    @ObservationIgnored private var legacy: Legacy?

    init(container: ModelContainer?, repository: LocalRecordRepository? = nil, now: Date = .now) {
        self.repository = repository ?? container.map { LocalRecordRepository(container: $0) }
        state.trackingStarted = now
        do { try load(recovering: now) } catch {
            writable = false; self.error = "Saved usage could not be read. Its original record is preserved; new calls are not being counted."
            return
        }
        // A failed conversion keeps the old record as the source of truth and is tried again before the next save.
        do { try convert(now: now) } catch { self.error = "Saved usage could not be moved to its new format. Its original record is preserved; new calls are not being counted." }
    }
    @discardableResult func begin(registration: String, model: String, purpose: AIRequestPurpose, effort: String? = nil, now: Date = .now) -> UUID? {
        var value = AIUsageRecord(registration: registration, model: AIUsageRules.modelLabel(model), purpose: purpose, started: now)
        value.effort = effort.flatMap { AIUsageRules.efforts.contains($0) ? $0 : nil }
        guard AIUsageRules.valid(value) else { return nil }
        return change(now: now) { $0.records.append(value) } ? value.id : nil
    }
    func finish(_ id: UUID?, outcome: AIRequestOutcome, tokens: AIReportedTokens? = nil, httpStatus: Int? = nil, now: Date = .now) {
        guard let id, outcome != .running, state.records.contains(where: { $0.id == id && $0.outcome == .running }) else { return }
        _ = change(now: now) { state in
            guard let index = state.records.firstIndex(where: { $0.id == id }) else { return }
            state.records[index].outcome = outcome; state.records[index].finished = max(now, state.records[index].started)
            state.records[index].tokens = tokens.flatMap { $0.valid ? $0 : nil }
            state.records[index].httpStatus = httpStatus.flatMap { (100...599).contains($0) ? $0 : nil }
        }
    }
    func records(registration: String, window: AIUsageWindow, now: Date = .now, calendar: Calendar = .current) -> [AIUsageRecord] {
        let start = window.start(now: now, calendar: calendar)
        return state.records.filter { $0.registration == registration && $0.started >= start && $0.started <= now }.sorted { $0.started > $1.started }
    }

    private static func ordered(_ a: AIUsageRecord, _ b: AIUsageRecord) -> Bool {
        a.started == b.started ? a.id.uuidString < b.id.uuidString : a.started < b.started
    }
    private static func validate(_ records: [AIUsageRecord]) throws {
        guard records.count <= AIUsageRules.maximumRecords, Set(records.map(\.id)).count == records.count,
              records.allSatisfy(AIUsageRules.valid) else { throw CocoaError(.fileReadCorruptFile) }
    }
    private static func byHour(_ records: [AIUsageRecord]) -> [Int: [AIUsageRecord]] {
        Dictionary(grouping: records) { hour($0.started) }
    }

    /// Reads the hourly records when their index exists, otherwise the old single record.
    /// `recovering` is the launch time: calls left running by an earlier launch become
    /// interrupted. A later re-read passes nil so this launch's running calls stay running.
    private func load(recovering now: Date?) throws {
        guard let repository else { return }
        func recovered(_ records: [AIUsageRecord]) -> [AIUsageRecord] {
            now.map { now in records.map { AIUsageRules.recovered($0, now: now) } } ?? records
        }
        if let indexData = try repository.read(Self.indexKey) {
            let index = try JSONDecoder().decode(Index.self, from: indexData)
            guard index.version == 1, Set(index.hours).count == index.hours.count else { throw CocoaError(.fileReadCorruptFile) }
            let parts = try repository.readAll(index.hours.map(Self.hourKey))
            var hours: [Int: [AIUsageRecord]] = [:]
            for hour in index.hours {
                guard let data = parts[Self.hourKey(hour)] else { throw CocoaError(.fileReadCorruptFile) }
                let records = try JSONDecoder().decode([AIUsageRecord].self, from: data)
                guard !records.isEmpty, records.allSatisfy({ AIUsageRules.valid($0) && Self.hour($0.started) == hour }) else { throw CocoaError(.fileReadCorruptFile) }
                hours[hour] = records
            }
            let records = index.hours.sorted().flatMap { hours[$0]! }
            try Self.validate(records)
            state = AIUsageState(trackingStarted: index.trackingStarted, truncatedBefore: index.truncatedBefore, records: recovered(records))
            savedIndex = indexData; savedHours = hours; legacy = nil
        } else if let record = try repository.read(Self.legacyKey) {
            let saved = try JSONDecoder().decode(AIUsageState.self, from: record)
            guard saved.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
            try Self.validate(saved.records)
            state = saved; state.records = recovered(saved.records)
            savedIndex = nil; savedHours = [:]; legacy = Legacy(bytes: record, state: saved)
        }
    }

    /// One-time conversion of the old single record. The hourly records are written and
    /// read back while the old record is still the only source of truth; the index that
    /// switches to them is saved only if they decode to exactly the old history and
    /// neither they nor the old record changed meanwhile. The old record is never rewritten.
    private func convert(now: Date) throws {
        guard let repository, let legacy else { return }
        let old = legacy.state, records = old.records.sorted(by: Self.ordered), hours = Self.byHour(records)
        var values: [String: Data] = [:]
        for (hour, part) in hours { values[Self.hourKey(hour)] = try JSONEncoder().encode(part) }
        let unchanged: [String: LocalRecordVersion] = [Self.indexKey: .missing, Self.legacyKey: .bytes(legacy.bytes)]
        // Hour records without an index are never read, so a part left by an earlier failed attempt is replaced here.
        if !values.isEmpty { try repository.write(values, now: now, expected: unchanged) }
        let stored = try repository.readAll(Array(values.keys))
        var readBack: [AIUsageRecord] = []
        for hour in hours.keys.sorted() {
            guard let data = stored[Self.hourKey(hour)], data == values[Self.hourKey(hour)] else { throw CocoaError(.fileWriteUnknown) }
            readBack += try JSONDecoder().decode([AIUsageRecord].self, from: data)
        }
        let index = try JSONEncoder().encode(Index(trackingStarted: old.trackingStarted, truncatedBefore: old.truncatedBefore, hours: hours.keys.sorted()))
        let decoded = try JSONDecoder().decode(Index.self, from: index)
        guard readBack == records, decoded.trackingStarted == old.trackingStarted, decoded.truncatedBefore == old.truncatedBefore else { throw CocoaError(.fileWriteUnknown) }
        try repository.write([Self.indexKey: index], now: now, expected: unchanged.merging(values.mapValues { LocalRecordVersion.bytes($0) }) { first, _ in first })
        savedIndex = index; savedHours = hours; self.legacy = nil
    }

    private func change(now: Date, action: (inout AIUsageState) -> Void) -> Bool {
        guard writable, repository != nil else { if error == nil { error = "Usage storage is unavailable. AI work can continue, but new calls are not being counted." }; return false }
        func revised() -> AIUsageState {
            var revised = state; action(&revised)
            let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: now) ?? now.addingTimeInterval(-30 * 86400)
            revised.records.sort(by: Self.ordered)
            let removed = revised.records.filter { $0.started < cutoff } + Array(revised.records.filter { $0.started >= cutoff }.dropLast(AIUsageRules.maximumRecords))
            revised.records = Array(revised.records.filter { $0.started >= cutoff }.suffix(AIUsageRules.maximumRecords))
            if let last = removed.last { revised.truncatedBefore = max(revised.truncatedBefore ?? .distantPast, last.started) }
            return revised
        }
        do {
            do { try convert(now: now); try save(revised(), now: now) } catch LocalRecordFailure.changed {
                // Another owner saved first: adopt its history, then apply this call once to that.
                try load(recovering: nil)
                try convert(now: now)
                try save(revised(), now: now)
            }
            error = nil; return true
        } catch { self.error = "Usage could not be saved. Counts may be incomplete; AI work is unchanged."; return false }
    }

    /// Writes the index and only the hours whose records differ from storage, in one transaction.
    private func save(_ revised: AIUsageState, now: Date) throws {
        guard let repository else { throw CocoaError(.fileWriteUnknown) }
        let hours = Self.byHour(revised.records)
        var values: [String: Data] = [:]
        for (hour, part) in hours where savedHours[hour] != part { values[Self.hourKey(hour)] = try JSONEncoder().encode(part) }
        let index = try JSONEncoder().encode(Index(trackingStarted: revised.trackingStarted, truncatedBefore: revised.truncatedBefore, hours: hours.keys.sorted()))
        values[Self.indexKey] = index
        try repository.write(values, removing: Set(savedHours.keys.filter { hours[$0] == nil }.map(Self.hourKey)), now: now,
                             expected: [Self.indexKey: LocalRecordVersion(savedIndex)])
        state = revised; savedIndex = index; savedHours = hours
    }
}
