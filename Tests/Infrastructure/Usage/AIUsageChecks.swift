import Foundation
import SwiftData

@main struct Checks {
    @MainActor static func main() throws {
        let tokens = AIReportedTokens.parse(["input_tokens":100,"output_tokens":20,"total_tokens":120,"input_tokens_details":["cached_tokens":40],"output_tokens_details":["reasoning_tokens":12]])!
        precondition(tokens.valid && tokens.total == 120)
        let cacheWrites = AIReportedTokens.parse(["input_tokens":100,"output_tokens":20,"total_tokens":120,"input_tokens_details":["cached_tokens":0,"cache_write_tokens":80]])!
        precondition(cacheWrites.valid && cacheWrites.cachedInput == 0 && cacheWrites.cacheWriteInput == 80)
        let noCacheReport = AIReportedTokens.parse(["input_tokens":100,"output_tokens":20,"total_tokens":120])!
        precondition(noCacheReport.cachedInput == nil && noCacheReport.cacheWriteInput == nil)
        precondition(AIReportedTokens.parse(["input_tokens":100,"output_tokens":20,"total_tokens":120,"input_tokens_details":["cache_write_tokens":101]])?.cacheWriteInput == nil)
        let oldTokenJSON = Data("{\"input\":100,\"output\":20,\"total\":120,\"cachedInput\":40}".utf8)
        let restoredOldTokens = try JSONDecoder().decode(AIReportedTokens.self, from: oldTokenJSON)
        precondition(restoredOldTokens.cacheWriteInput == nil)
        let invalidCounts: [Any] = [true, -1, 1.5, "100", Double.infinity, 1_000_000_001]
        for invalid in invalidCounts {
            precondition(AIReportedTokens.parse(["input_tokens":invalid,"output_tokens":20,"total_tokens":120]) == nil)
        }
        precondition(AIReportedTokens.parse(["input_tokens":100,"output_tokens":20,"total_tokens":121]) == nil)
        precondition(AIReportedTokens.parse(["input_tokens":0,"output_tokens":0,"total_tokens":0])?.total == 0)
        precondition(AIReportedTokens.parse(["input_tokens":100,"output_tokens":20,"total_tokens":120,"input_tokens_details":["cached_tokens":101]])?.cachedInput == nil)
        let now = Date(timeIntervalSince1970:2_000_000_000)
        let container = try ModelContainer(for:CachedDashboard.self, configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let store = AIUsageStore(container:container,now:now)
        let a = store.begin(registration:"account-a",model:"gpt-test",purpose:.conversation,now:now)!
        let b = store.begin(registration:"account-b",model:"gpt-test",purpose:.learning,now:now)!
        store.finish(a,outcome:.completed,tokens:tokens,now:now)
        store.finish(a,outcome:.failed,now:now)
        precondition(store.records(registration:"account-a",window:.today,now:now).count == 1)
        let summary = AIUsageRules.summary(store.records(registration:"account-a",window:.today,now:now))
        precondition(summary.calls == 1 && summary.completed == 1 && summary.total == 120 && summary.cachedInput == 40 && summary.reasoningOutput == 12)
        precondition(summary.cachedReportedCalls == 1 && summary.cacheWriteReportedCalls == 0)
        var unknownUsage = AIUsageRecord(registration:"account-a",model:"gpt-test",purpose:.conversation,started:now)
        unknownUsage.tokens = noCacheReport
        let unknownSummary = AIUsageRules.summary([unknownUsage])
        precondition(unknownSummary.reportedCalls == 1 && unknownSummary.cachedReportedCalls == 0 && unknownSummary.cacheWriteReportedCalls == 0)
        let recovered = AIUsageStore(container:container,now:now)
        precondition(recovered.state.records.first(where:{$0.id == b})?.outcome == .interrupted)
        precondition(recovered.state.records.first(where:{$0.id == a})?.outcome == .completed)
        let failure = recovered.begin(registration:"account-a",model:"Bearer secret",purpose:.brief,now:now)!
        recovered.finish(failure,outcome:.failed,httpStatus:429,now:now)
        precondition(recovered.state.records.first(where:{$0.id == failure})?.model == "Unavailable")
        let json = String(decoding:try JSONEncoder().encode(recovered.state),as:UTF8.self)
        precondition(!json.contains("Bearer secret") && !json.contains("prompt") && !json.contains("response"))
        let retained = recovered.begin(registration:"account-a",model:"gpt-test",purpose:.suggestions,now:now.addingTimeInterval(31*86400))!
        precondition(recovered.state.records.map(\.id) == [retained] && recovered.state.truncatedBefore != nil)
        var london = Calendar(identifier:.gregorian);london.timeZone = TimeZone(identifier:"Europe/London")!
        let formatter = ISO8601DateFormatter()
        let before = formatter.date(from:"2026-10-05T22:59:00Z")!, after = formatter.date(from:"2026-10-05T23:01:00Z")!
        precondition(before < AIUsageWindow.today.start(now:after,calendar:london))
        let corruptContainer = try ModelContainer(for:CachedDashboard.self,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let original = Data("not json".utf8)
        corruptContainer.mainContext.insert(CachedDashboard(key:"paAIUsage",data:original));try corruptContainer.mainContext.save()
        let corrupt = AIUsageStore(container:corruptContainer)
        precondition(corrupt.error != nil && corrupt.begin(registration:"account",model:"test",purpose:.conversation) == nil)
        let preserved = try corruptContainer.mainContext.fetch(FetchDescriptor<CachedDashboard>()).first!.data
        precondition(preserved == original)
        try storageChecks(tokens: tokens)
        print("PASS: provider counts, unknown/invalid metadata, account isolation, terminal outcomes, interrupted recovery, privacy, retention, local-day boundaries and corrupt-store preservation")
    }

    /// Counts what each save hands to storage and can fail a chosen commit.
    final class Meter { var commits = 0, bytes = 0, failAt: Int? = nil }

    /// Hourly storage: bytes saved per call, one-time conversion of the old single record, and its failure paths.
    @MainActor static func storageChecks(tokens: AIReportedTokens) throws {
        func check(_ passed: Bool, _ message: String) { precondition(passed, message) }
        func memory() throws -> ModelContainer { try ModelContainer(for: CachedDashboard.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)) }
        func metered(_ container: ModelContainer, _ meter: Meter) -> LocalRecordRepository {
            LocalRecordRepository(container: container, beforeCommit: { context in
                meter.commits += 1
                if meter.failAt == meter.commits { throw CocoaError(.fileWriteUnknown) }
                for row in context.insertedModelsArray + context.changedModelsArray { meter.bytes += (row as? CachedDashboard)?.data.count ?? 0 }
            })
        }
        func keys(_ container: ModelContainer) throws -> Set<String> { Set(try ModelContext(container).fetch(FetchDescriptor<CachedDashboard>()).map(\.key)) }
        func finished(_ started: Date, _ index: Int) -> AIUsageRecord {
            var record = AIUsageRecord(registration: "fictional-account-5d0c1f3a-7b2e-4c19", model: "gpt-fictional-codex", purpose: AIRequestPurpose.allCases[index % AIRequestPurpose.allCases.count], started: started)
            record.finished = started.addingTimeInterval(12); record.outcome = .completed; record.tokens = tokens; record.httpStatus = 200
            return record
        }
        let end = Date(timeIntervalSince1970: 2_000_000_000)
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: end)!

        // Measured run: 50 calls on top of 30 days x 100 calls, as the old single record.
        let history = (0..<30).flatMap { day in (0..<100).map { finished(cutoff.addingTimeInterval(Double(day) * 86400 + 60 + Double($0) * 504), $0) } }
        let oldState = AIUsageState(trackingStarted: cutoff.addingTimeInterval(-86400), truncatedBefore: cutoff.addingTimeInterval(-3600), records: history)
        let oldBytes = try JSONEncoder().encode(oldState)
        let db = try memory(), plain = LocalRecordRepository(container: db), meter = Meter()
        try plain.write([AIUsageStore.legacyKey: oldBytes])
        let probe = Meter(), probeDB = try memory()
        try metered(probeDB, probe).write(["fictional": Data(count: 1234)]); try metered(probeDB, probe).write(["fictional": Data(count: 100)])
        check(probe.commits == 2 && probe.bytes == 1334, "The meter counts exactly the inserted and replaced record bytes")
        let store = AIUsageStore(container: db, repository: metered(db, meter), now: end)
        check(store.error == nil && store.state.records == history && store.state.trackingStarted == oldState.trackingStarted && store.state.truncatedBefore == oldState.truncatedBefore, "A converted history reads identically")
        check(try meter.commits == 2 && plain.read(AIUsageStore.legacyKey) == oldBytes, "Conversion is two commits and never rewrites the old record")
        let conversionBytes = meter.bytes, hourRecords = try keys(db).count - 2
        meter.bytes = 0; meter.commits = 0
        var singleRecordBytes = 0
        for call in 0..<50 {
            let time = end.addingTimeInterval(Double(call) * 120)
            let id = store.begin(registration: "fictional-account-5d0c1f3a-7b2e-4c19", model: "gpt-fictional-codex", purpose: .emailReview, now: time)!
            singleRecordBytes += try JSONEncoder().encode(store.state).count
            store.finish(id, outcome: .completed, tokens: tokens, httpStatus: 200, now: time.addingTimeInterval(9))
            singleRecordBytes += try JSONEncoder().encode(store.state).count
        }
        check(store.error == nil && meter.commits == 100 && store.state.records.count < 3050 && store.state.truncatedBefore! > oldState.truncatedBefore!, "The run saved every call and applied retention")
        check(singleRecordBytes >= meter.bytes * 10, "Hourly records must cut saved bytes at least tenfold")
        print("MEASURED usage, 50 calls on 3,000 records over 30 days: single record \(singleRecordBytes) bytes; hourly records \(meter.bytes) bytes; \(singleRecordBytes / max(meter.bytes, 1))x less. One-time conversion wrote \(conversionBytes) bytes in \(hourRecords) hour records plus the index; the old record is \(oldBytes.count) bytes.")
        let silent = Meter(), reopened = AIUsageStore(container: db, repository: metered(db, silent), now: end.addingTimeInterval(7200))
        check(silent.commits == 0 && reopened.error == nil && reopened.state.records == store.state.records && reopened.state.truncatedBefore == store.state.truncatedBefore && reopened.state.trackingStarted == oldState.trackingStarted, "A second launch reads the hourly records and converts nothing")
        check(try plain.read(AIUsageStore.legacyKey) == oldBytes, "An older copy of 3PO still finds its record exactly as it was at conversion")

        // Conversion detail: a small old record with a call left running.
        var running = AIUsageRecord(registration: "fictional-account", model: "gpt-test", purpose: .brief, started: end.addingTimeInterval(-40)); running.outcome = .running
        let small = [finished(end.addingTimeInterval(-8000), 0), finished(end.addingTimeInterval(-7990), 1), finished(end.addingTimeInterval(-4000), 2), finished(end.addingTimeInterval(-50), 3), running]
        let smallState = AIUsageState(trackingStarted: end.addingTimeInterval(-9000), truncatedBefore: nil, records: small)
        let smallBytes = try JSONEncoder().encode(smallState)
        func seeded() throws -> ModelContainer { let container = try memory(); try LocalRecordRepository(container: container).write([AIUsageStore.legacyKey: smallBytes]); return container }
        func hourKeys(_ container: ModelContainer) throws -> [String] { try keys(container).filter { $0.hasPrefix("paAIUsage.chunked.hour.") }.sorted { Int($0.split(separator: ".").last!)! < Int($1.split(separator: ".").last!)! } }
        func stored(_ container: ModelContainer) throws -> [AIUsageRecord] {
            let repository = LocalRecordRepository(container: container)
            return try hourKeys(container).flatMap { try JSONDecoder().decode([AIUsageRecord].self, from: repository.read($0)!) }
        }
        let convertedDB = try seeded(), converted = AIUsageStore(container: convertedDB, now: end)
        check(try converted.error == nil && keys(convertedDB).contains(AIUsageStore.indexKey) && hourKeys(convertedDB).count == Set(small.map { AIUsageStore.hour($0.started) }).count, "The old record becomes an index plus one record per hour")
        check(try stored(convertedDB) == small && LocalRecordRepository(container: convertedDB).read(AIUsageStore.legacyKey) == smallBytes, "Converted records decode identical to the old ones, running call included, and the old bytes stay")
        check(converted.state.records.last?.outcome == .interrupted && converted.state.records.dropLast() == small.dropLast() && converted.state.trackingStarted == smallState.trackingStarted && converted.state.truncatedBefore == nil, "Launch recovery and tracking dates are unchanged by conversion")

        // A failed first step leaves only the old record; the next save converts.
        for failingCommit in [1, 2] {
            let failedDB = try seeded(), failing = Meter(); failing.failAt = failingCommit
            let failed = AIUsageStore(container: failedDB, repository: metered(failedDB, failing), now: end)
            check(failed.error != nil && failed.state.records.count == small.count, "A failed conversion keeps the old history readable")
            check(try !keys(failedDB).contains(AIUsageStore.indexKey) && LocalRecordRepository(container: failedDB).read(AIUsageStore.legacyKey) == smallBytes, "A failed conversion leaves the old record intact and still the source of truth")
            check(try hourKeys(failedDB).isEmpty == (failingCommit == 1), "Only the switch-over step can leave unread hour records behind")
            let later = AIUsageStore(container: failedDB, now: end)
            check(try later.error == nil && stored(failedDB) == small, "The next launch converts the untouched old record")
            let retryDB = try seeded(), retrying = Meter(); retrying.failAt = failingCommit
            let retry = AIUsageStore(container: retryDB, repository: metered(retryDB, retrying), now: end)
            let counted = retry.begin(registration: "fictional-account", model: "gpt-test", purpose: .brief, now: end)
            check(try counted != nil && retry.error == nil && stored(retryDB).count == small.count + 1, "The next call retries conversion before it is counted")
        }

        // Unreadable hourly storage is preserved and read-only.
        let brokenDB = try seeded(); _ = AIUsageStore(container: brokenDB, now: end)
        let brokenRepository = LocalRecordRepository(container: brokenDB)
        try brokenRepository.write([:], removing: [try hourKeys(brokenDB)[0]])
        let beforeBroken = try keys(brokenDB), brokenIndex = try brokenRepository.read(AIUsageStore.indexKey)
        let broken = AIUsageStore(container: brokenDB, now: end)
        check(broken.error != nil && broken.begin(registration: "fictional-account", model: "gpt-test", purpose: .brief, now: end) == nil, "A missing hour record blocks counting")
        check(try keys(brokenDB) == beforeBroken && brokenRepository.read(AIUsageStore.indexKey) == brokenIndex, "Unreadable hourly storage is left exactly as found")

        // Two owners of one store both keep counting.
        let sharedDB = try seeded(), first = AIUsageStore(container: sharedDB, now: end), second = AIUsageStore(container: sharedDB, now: end)
        let one = first.begin(registration: "fictional-account", model: "gpt-test", purpose: .brief, now: end)!
        let two = second.begin(registration: "fictional-account", model: "gpt-test", purpose: .brief, now: end.addingTimeInterval(1))!
        first.finish(one, outcome: .completed, now: end.addingTimeInterval(2))
        let both = AIUsageStore(container: sharedDB, now: end.addingTimeInterval(3)).state.records
        check(first.error == nil && second.error == nil && both.count == small.count + 2 && both.first { $0.id == one }?.outcome == .completed && both.contains { $0.id == two }, "A stale owner adopts the other's saved calls instead of overwriting them")
        print("PASS: hourly usage storage, measured saving, one-time conversion with readback, failed-conversion recovery, unreadable-part preservation and two-owner saves")
    }
}
