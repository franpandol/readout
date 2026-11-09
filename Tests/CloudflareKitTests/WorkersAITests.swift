import Testing
import Foundation
@testable import CloudflareKit

@Suite struct WorkersAITests {
    static let now = ISO8601DateFormatter().date(from: "2026-11-08T12:00:00Z")!

    private func makeDB() throws -> SQLiteDatabase {
        let db = try SQLiteDatabase(path: ":memory:"); try Migrator.migrate(db); return db
    }

    private static func route(_ req: URLRequest, failAI: Bool = false, counter: Recorder<String>? = nil) -> StubResponse {
        Phase3SyncTests.extraRoute(req, failAI: failAI, counter: counter) ?? Phase2SyncTests.route(req)
    }

    // MARK: aggregation

    @Test func aggregatorSumsNeuronsAndRequestsForToday() {
        let rows = [AIUsage(model: "a", neurons: 6500.5, requests: 40), AIUsage(model: "b", neurons: 999.5, requests: 10)]
        let v = UsageAggregator.aiWindows(rows)
        #expect(v.contains(UsageValue(source: "ai", metric: "neurons", window: "today", value: 7500)))
        #expect(v.contains(UsageValue(source: "ai", metric: "requests", window: "today", value: 50)))
    }

    @Test func aggregatorReturnsZerosWhenNoUsage() {
        let v = UsageAggregator.aiWindows([])
        #expect(v.first { $0.metric == "neurons" }?.value == 0)
    }

    // MARK: API

    @Test func queryStartsAtMidnightUTCAndIsReadOnly() async throws {
        let bodies = Recorder<String>()
        let client = makeStubbedClient { req in
            bodies.add(String(data: req.httpBody ?? Data(), encoding: .utf8) ?? "")
            return Self.route(req)
        }
        let midnight = ISO8601DateFormatter().date(from: "2026-11-08T00:00:00Z")!
        let rows = try await client.workersAIUsage(accountID: "acc1", from: midnight, to: Self.now)
        #expect(rows.count == 2)
        #expect(rows.map(\.neurons).reduce(0, +) == 7500)
        let body = try #require(bodies.all.first { $0.contains("aiInferenceAdaptiveGroups") })
        #expect(body.contains("2026-11-08T00:00:00Z"))
        #expect(!body.lowercased().contains("mutation"))
    }

    // MARK: sync

    @Test func syncStoresTodaysNeurons() async throws {
        let db = try makeDB()
        let client = makeStubbedClient { Self.route($0) }
        let summary = await SyncService(client: client, db: db, now: { Self.now }).run(accountID: "acc1")
        #expect(summary.success, "\(summary.failures)")
        let snap = try SnapshotReader(db: db).read()
        #expect(snap.usage("ai", "neurons", "today") == 7500)
        #expect(snap.usage("ai", "requests", "today") == 50)
        #expect(snap.sections["workers_ai"]?.ok == true)
    }

    @Test func syncIsThrottledUntilForced() async throws {
        let db = try makeDB()
        let calls = Recorder<String>()
        let clock = Recorder<Date>()
        clock.add(Self.now)
        let client = makeStubbedClient { req in
            if String(data: req.httpBody ?? Data(), encoding: .utf8)?.contains("aiInferenceAdaptiveGroups") == true { calls.add("ai") }
            return Self.route(req)
        }
        let service = SyncService(client: client, db: db, now: { clock.all.last! })

        _ = await service.run(accountID: "acc1")
        #expect(calls.all.count == 1)

        clock.add(Self.now.addingTimeInterval(60))        // within the 5-minute interval
        _ = await service.run(accountID: "acc1")
        #expect(calls.all.count == 1)

        clock.add(Self.now.addingTimeInterval(6 * 60))    // past the interval
        _ = await service.run(accountID: "acc1")
        #expect(calls.all.count == 2)

        _ = await service.run(accountID: "acc1", force: true)
        #expect(calls.all.count == 3)
    }

    @Test func aiFailureIsIsolatedAndKeepsPreviousRows() async throws {
        let db = try makeDB()
        let okClient = makeStubbedClient { Self.route($0) }
        _ = await SyncService(client: okClient, db: db, now: { Self.now }).run(accountID: "acc1")

        let badClient = makeStubbedClient { Self.route($0, failAI: true) }
        let summary = await SyncService(client: badClient, db: db, now: { Self.now }).run(accountID: "acc1", force: true)
        #expect(Set(summary.failures.keys) == ["workers_ai"])
        let snap = try SnapshotReader(db: db).read()
        #expect(snap.usage("ai", "neurons", "today") == 7500)   // previous value retained
        #expect(snap.sections["workers_ai"]?.ok == false)
        #expect(snap.sections["traffic"]?.ok == true)
    }
}

@Suite struct AIAllowanceTests {
    static let now = ISO8601DateFormatter().date(from: "2026-11-08T19:30:00Z")!

    @Test func fractionIsUsedOverLimitAndCanExceedOne() {
        #expect(AIAllowance(used: 2_500, limit: 10_000, updatedAt: Self.now, now: Self.now).fraction == 0.25)
        #expect(AIAllowance(used: 12_000, limit: 10_000, updatedAt: Self.now, now: Self.now).fraction == 1.2)
    }

    @Test func resetCountdownTargetsNextMidnightUTC() {
        let a = AIAllowance(used: 0, limit: 10_000, updatedAt: Self.now, now: Self.now)
        #expect(a.untilReset == 4.5 * 3600)
        #expect(a.resetDescription == "4h 30m")
        let soon = AIAllowance(used: 0, limit: 10_000, updatedAt: Self.now, now: ISO8601DateFormatter().date(from: "2026-11-08T23:41:00Z")!)
        #expect(soon.resetDescription == "19m")
    }

    @Test func valueFromBeforeTodaysResetIsTreatedAsZero() {
        let yesterday = ISO8601DateFormatter().date(from: "2026-11-07T23:58:00Z")!
        let a = AIAllowance(used: 9_900, limit: 10_000, updatedAt: yesterday, now: Self.now)
        #expect(a.used == 0 && a.isStale)
        #expect(!AIAllowance(used: 9_900, limit: 10_000, updatedAt: Self.now, now: Self.now).isStale)
    }

    @Test func levelMatchesAlertThresholds() {
        func level(_ used: Double) -> AIAllowance.Level {
            AIAllowance(used: used, limit: 10_000, updatedAt: Self.now, now: Self.now).level(warnPercent: 80)
        }
        #expect(level(7_999) == .ok && level(8_000) == .warning && level(10_000) == .exceeded)
        #expect(AIAllowance(used: 8_000, limit: 10_000, updatedAt: Self.now, now: Self.now).level(warnPercent: nil) == .ok)
    }
}
