import Testing
import Foundation
@testable import CloudflareKit

@Suite struct SyncServiceTests {
    /// All sections: resource paths first, then account/zones/workers.
    static func route(_ req: URLRequest, workers: StubResponse? = nil) -> StubResponse {
        Phase3SyncTests.extraRoute(req) ?? Phase2SyncTests.resourceRoute(req) ?? baseRoute(req, workers: workers)
    }

    static func baseRoute(_ req: URLRequest, workers: StubResponse? = nil) -> StubResponse {
        let path = req.url!.path
        if path.hasSuffix("/workers/scripts") {
            return workers ?? .json(#"{"success":true,"errors":[],"result":[{"id":"w1","modified_on":"2026-01-02T03:04:05Z"}]}"#)
        }
        if path.hasSuffix("/zones") {
            return .json(#"{"success":true,"errors":[],"result":[{"id":"z1","name":"a.com","status":"active","paused":false,"plan":{"name":"Free Website"}}],"result_info":{"page":1,"per_page":50,"total_pages":1}}"#)
        }
        return .json(#"{"success":true,"errors":[],"result":{"id":"acc1","name":"Acme","type":"standard"}}"#)
    }

    private func makeDB() throws -> SQLiteDatabase {
        let db = try SQLiteDatabase(path: ":memory:")
        try Migrator.migrate(db)
        return db
    }

    @Test func fullSyncWritesSnapshotAndSuccessfulRun() async throws {
        let db = try makeDB()
        let client = makeStubbedClient { Self.route($0) }
        let now = Date(timeIntervalSince1970: 5_000)
        let summary = await SyncService(client: client, db: db, now: { now }).run(accountID: "acc1")
        #expect(summary.success)
        let snap = try SnapshotReader(db: db).read()
        #expect(snap.account?.name == "Acme")
        #expect(snap.zones.map(\.name) == ["a.com"])
        #expect(snap.workers.map(\.name) == ["w1"])
        #expect(snap.lastSuccess?.startedAt == now)
    }

    @Test func oneFailingSectionKeepsOthersAndPreviousRows() async throws {
        let db = try makeDB()
        let t0 = Date(timeIntervalSince1970: 1_000)
        // First sync succeeds.
        _ = await SyncService(client: makeStubbedClient { Self.route($0) }, db: db, now: { t0 }).run(accountID: "acc1")
        // Second: workers 403, and zones now empty.
        let client = makeStubbedClient { Self.route($0, workers: .json(#"{"success":false,"errors":[{"message":"Authentication error"}]}"#, status: 403)) }
        let t1 = Date(timeIntervalSince1970: 2_000)
        let summary = await SyncService(client: client, db: db, now: { t1 }).run(accountID: "acc1")
        #expect(!summary.success)
        #expect(summary.failures.keys.contains("workers"))
        let snap = try SnapshotReader(db: db).read()
        #expect(snap.workers.map(\.name) == ["w1"], "stale rows are kept when a section fails")
        #expect(snap.sections["workers"]?.ok == false)
        #expect(snap.sections["workers"]?.error?.contains("ermission") == true)
        #expect(snap.sections["zones"]?.ok == true)
        #expect(snap.lastRun?.success == false)
        #expect(snap.lastSuccess?.startedAt == t0)
    }

    @Test func successfulSyncReplacesRemovedRows() async throws {
        let db = try makeDB()
        _ = await SyncService(client: makeStubbedClient { Self.route($0) }, db: db, now: { Date() }).run(accountID: "acc1")
        let empty = makeStubbedClient { Self.route($0, workers: .json(#"{"success":true,"errors":[],"result":[]}"#)) }
        _ = await SyncService(client: empty, db: db, now: { Date() }).run(accountID: "acc1")
        #expect(try SnapshotReader(db: db).read().workers.isEmpty)
    }

    @Test func emptyDatabaseReadsAsEmptySnapshot() throws {
        let snap = try SnapshotReader(db: makeDB()).read()
        #expect(snap.account == nil && snap.zones.isEmpty && snap.lastRun == nil)
    }

    @Test func resolvesSingleAccountAutomatically() async throws {
        let client = makeStubbedClient { _ in .json(#"{"success":true,"errors":[],"result":[{"id":"only","name":"Acme","type":"standard"}]}"#) }
        #expect(try await AccountResolver.resolve(configured: nil, client: client) == "only")
        #expect(try await AccountResolver.resolve(configured: "given", client: client) == "given")
    }

    @Test func multipleAccountsRequireExplicitID() async {
        let client = makeStubbedClient { _ in .json(#"{"success":true,"errors":[],"result":[{"id":"a","name":"A","type":"standard"},{"id":"b","name":"B","type":"standard"}]}"#) }
        await #expect(throws: APIError.self) { _ = try await AccountResolver.resolve(configured: nil, client: client) }
    }
}
