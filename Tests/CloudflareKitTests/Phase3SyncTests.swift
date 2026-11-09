import Testing
import Foundation
@testable import CloudflareKit

@Suite struct Phase3SyncTests {
    static let now = ISO8601DateFormatter().date(from: "2026-11-08T12:00:00Z")!

    static func gql(_ data: String) -> StubResponse { .json(#"{"data":\#(data),"errors":null}"#) }

    /// Stub for GraphQL (routed on query text) and billing endpoints. nil = not ours.
    static func extraRoute(_ req: URLRequest, failR2Usage: Bool = false, failAI: Bool = false, counter: Recorder<String>? = nil) -> StubResponse? {
        let path = req.url!.path
        if path.hasSuffix("/graphql") {
            let body = String(data: req.httpBody ?? Data(), encoding: .utf8) ?? ""
            counter?.add("graphql")
            if body.contains("httpRequests1dGroups") {
                return gql(#"{"viewer":{"zones":[{"zoneTag":"z1","httpRequests1dGroups":[{"dimensions":{"date":"2026-11-08"},"sum":{"requests":100,"bytes":2000,"responseStatusMap":[{"edgeResponseStatus":200,"requests":95},{"edgeResponseStatus":502,"requests":5}]}},{"dimensions":{"date":"2026-11-05"},"sum":{"requests":50,"bytes":1000,"responseStatusMap":[{"edgeResponseStatus":200,"requests":50}]}},{"dimensions":{"date":"2026-10-31"},"sum":{"requests":10,"bytes":100,"responseStatusMap":[]}}]}]}}"#)
            }
            if body.contains("httpRequests1hGroups") {
                return gql(#"{"viewer":{"zones":[{"zoneTag":"z1","httpRequests1hGroups":[{"dimensions":{"datetime":"2026-11-08T10:00:00Z"},"sum":{"requests":30,"bytes":600,"responseStatusMap":[{"edgeResponseStatus":500,"requests":3}]}}]}]}}"#)
            }
            if body.contains("workersInvocationsAdaptive") {
                return gql(#"{"viewer":{"accounts":[{"workersInvocationsAdaptive":[]}]}}"#)
            }
            if body.contains("aiInferenceAdaptiveGroups") {
                if failAI { return .json(#"{"data":null,"errors":[{"message":"query too expensive"}]}"#) }
                return gql(#"{"viewer":{"accounts":[{"models":[{"dimensions":{"modelId":"@cf/meta/llama-3.1-8b-instruct"},"sum":{"totalNeurons":6500.5,"totalInputTokens":120000,"totalOutputTokens":30000,"totalInferenceTimeMs":40000},"count":40},{"dimensions":{"modelId":"@cf/baai/bge-base-en-v1.5"},"sum":{"totalNeurons":999.5,"totalInputTokens":5000,"totalOutputTokens":0,"totalInferenceTimeMs":1000},"count":10}],"sources":[{"dimensions":{"requestSource":"binding"},"sum":{"totalNeurons":7000},"count":45},{"dimensions":{"requestSource":"rest"},"sum":{"totalNeurons":500},"count":5}],"tags":[{"dimensions":{"tag":""},"sum":{"totalNeurons":6000},"count":40},{"dimensions":{"tag":"blog"},"sum":{"totalNeurons":1500},"count":10}],"errors":[{"dimensions":{"errorCode":3040},"count":2}],"hourly":[{"dimensions":{"datetimeHour":"2026-11-08T10:00:00Z"},"sum":{"totalNeurons":5000}},{"dimensions":{"datetimeHour":"2026-11-08T11:00:00Z"},"sum":{"totalNeurons":2500}}],"daily":[{"dimensions":{"date":"2026-11-08"},"sum":{"totalNeurons":7500}},{"dimensions":{"date":"2026-11-06"},"sum":{"totalNeurons":3000}}]}]}}"#)
            }
            if failR2Usage && body.contains("r2") {
                return .json(#"{"data":null,"errors":[{"message":"query too expensive"}]}"#)
            }
            if body.contains("r2StorageAdaptiveGroups") {
                return gql(#"{"viewer":{"accounts":[{"r2StorageAdaptiveGroups":[{"dimensions":{"bucketName":"media"},"max":{"payloadSize":20000000000,"metadataSize":0,"objectCount":7}}]}]}}"#)
            }
            if body.contains("r2OperationsAdaptiveGroups") {
                return gql(#"{"viewer":{"accounts":[{"r2OperationsAdaptiveGroups":[{"dimensions":{"actionType":"PutObject"},"sum":{"requests":3000000}},{"dimensions":{"actionType":"GetObject"},"sum":{"requests":20000000}}]}]}}"#)
            }
            return gql(#"{"viewer":{"zones":[]}}"#)
        }
        if path.hasSuffix("/subscriptions") {
            counter?.add("subscriptions")
            return .json(#"{"success":true,"errors":[],"result":[{"id":"s1","rate_plan":{"public_name":"Workers Paid"},"price":5,"currency":"USD","frequency":"monthly","state":"Paid","current_period_end":"2026-11-17T00:00:00Z"}]}"#)
        }
        if path.hasSuffix("/billing/history") {
            counter?.add("history")
            return .json(#"{"success":true,"errors":[],"result":[{"id":"i2","type":"invoice","occurred_at":"2026-10-26T10:00:00Z","amount_to_pay":10.46,"currency":"usd","status":"CLOSED"},{"id":"i1","type":"invoice","occurred_at":"2026-09-26T10:00:00Z","amount_to_pay":10.44,"currency":"usd","status":"CLOSED"}],"result_info":{"page":1,"per_page":50}}"#)
        }
        return nil
    }

    private func makeDB() throws -> SQLiteDatabase {
        let db = try SQLiteDatabase(path: ":memory:"); try Migrator.migrate(db); return db
    }

    private static func route(_ req: URLRequest, counter: Recorder<String>? = nil, failR2Usage: Bool = false) -> StubResponse {
        extraRoute(req, failR2Usage: failR2Usage, counter: counter) ?? Phase2SyncTests.route(req)
    }

    @Test func syncStoresUsageBillingAndR2Storage() async throws {
        let db = try makeDB()
        let client = makeStubbedClient { Self.route($0) }
        let summary = await SyncService(client: client, db: db, now: { Self.now }).run(accountID: "acc1")
        #expect(summary.success, "\(summary.failures)")
        let snap = try SnapshotReader(db: db).read()

        #expect(snap.usage("http", "requests", "24h") == 30)
        #expect(snap.usage("http", "errors", "24h") == 3)
        #expect(snap.usage("http", "requests", "7d") == 150)
        #expect(snap.usage("http", "errors", "7d") == 5)
        #expect(snap.usage("http", "requests", "mtd") == 150)
        #expect(snap.usage("r2", "ops_class_a", "mtd") == 3_000_000)
        #expect(snap.dailySeries.contains { $0.date == "2026-11-08" && $0.metric == "requests" && $0.value == 100 })
        #expect(snap.r2Storage.first?.payloadBytes == 20_000_000_000)
        #expect(snap.subscriptions.map(\.name) == ["Workers Paid"])
        #expect(snap.invoices.map(\.id) == ["i2", "i1"])

        let est = snap.costEstimate()
        #expect(abs(est.total - 17.75) < 0.001)   // 5 subscription + 12.75 R2 overage
        #expect(snap.nextInvoice() != nil)
        #expect(Set(snap.sections.keys).isSuperset(of: ["traffic", "workers_usage", "r2_usage", "billing"]))
    }

    @Test func usageAndBillingAreThrottledButCoreSectionsAreNot() async throws {
        let db = try makeDB()
        let calls = Recorder<String>()
        let clock = Recorder<Date>()
        clock.add(Self.now)
        let client = makeStubbedClient { Self.route($0, counter: calls) }
        let service = SyncService(client: client, db: db, now: { clock.all.last! })

        _ = await service.run(accountID: "acc1")
        let afterFirst = calls.all.count
        #expect(afterFirst > 0)

        clock.add(Self.now.addingTimeInterval(240))           // 4 min later: still fresh (Workers AI refreshes every 5)
        _ = await service.run(accountID: "acc1")
        #expect(calls.all.count == afterFirst, "no GraphQL/billing calls inside the throttle window")

        clock.add(Self.now.addingTimeInterval(20 * 60))        // 20 min: usage due, billing not
        _ = await service.run(accountID: "acc1")
        #expect(calls.all.contains("graphql") && calls.all.filter { $0 == "subscriptions" }.count == 1)

        clock.add(Self.now.addingTimeInterval(7 * 3600))       // 7 h: billing due again
        _ = await service.run(accountID: "acc1")
        #expect(calls.all.filter { $0 == "subscriptions" }.count == 2)
    }

    @Test func forceBypassesThrottle() async throws {
        let db = try makeDB()
        let calls = Recorder<String>()
        let service = SyncService(client: makeStubbedClient { Self.route($0, counter: calls) }, db: db, now: { Self.now })
        _ = await service.run(accountID: "acc1")
        let n = calls.all.filter { $0 == "subscriptions" }.count
        _ = await service.run(accountID: "acc1", force: true)
        #expect(calls.all.filter { $0 == "subscriptions" }.count == n + 1)
    }

    @Test func failedUsageSectionIsRetriedNextRunAndIsolated() async throws {
        let db = try makeDB()
        let t = Recorder<Date>(); t.add(Self.now)
        let bad = SyncService(client: makeStubbedClient { Self.route($0, failR2Usage: true) }, db: db, now: { t.all.last! })
        let summary = await bad.run(accountID: "acc1")
        #expect(summary.failures.keys.sorted() == ["r2_usage"])
        let snap = try SnapshotReader(db: db).read()
        #expect(snap.usage("http", "requests", "7d") == 150, "traffic still stored")
        #expect(snap.sections["r2_usage"]?.ok == false)

        t.add(Self.now.addingTimeInterval(300))
        let good = SyncService(client: makeStubbedClient { Self.route($0) }, db: db, now: { t.all.last! })
        let retry = await good.run(accountID: "acc1")
        #expect(retry.success, "failed section is not throttled, so it retries immediately")
    }

    @Test func usageWindowsAreReplacedNotAccumulated() async throws {
        let db = try makeDB()
        let service = SyncService(client: makeStubbedClient { Self.route($0) }, db: db, now: { Self.now })
        _ = await service.run(accountID: "acc1")
        _ = await service.run(accountID: "acc1", force: true)
        let rows = try db.query("SELECT COUNT(*) AS n FROM usage_windows WHERE source='http' AND metric='requests' AND span='7d'")
        #expect(rows.first?.int("n") == 1)
    }
}
