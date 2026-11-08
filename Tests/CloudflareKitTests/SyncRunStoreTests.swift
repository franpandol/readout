import Testing
import Foundation
@testable import CloudflareKit

@Suite struct SyncRunStoreTests {
    private func makeStore() throws -> SyncRunStore {
        let db = try SQLiteDatabase(path: ":memory:")
        try Migrator.migrate(db)
        return SyncRunStore(db: db)
    }

    @Test func noRunsMeansNilLatest() throws {
        #expect(try makeStore().latest() == nil)
    }

    @Test func recordsSuccessfulRun() throws {
        let store = try makeStore()
        let start = Date(timeIntervalSince1970: 1_000)
        try store.record(startedAt: start, finishedAt: start.addingTimeInterval(2), error: nil)
        let run = try #require(try store.latest())
        #expect(run.success)
        #expect(run.error == nil)
        #expect(run.startedAt == start)
    }

    @Test func lastSuccessSkipsFailures() throws {
        let store = try makeStore()
        let t = Date(timeIntervalSince1970: 1_000)
        try store.record(startedAt: t, finishedAt: t, error: nil)
        try store.record(startedAt: t.addingTimeInterval(60), finishedAt: t.addingTimeInterval(60), error: "boom")
        #expect(try store.latest()?.success == false)
        #expect(try store.lastSuccess()?.startedAt == t)
    }

    @Test func stalenessUsesThreshold() {
        let now = Date(timeIntervalSince1970: 10_000)
        #expect(Staleness.isStale(lastSuccess: nil, now: now, maxAge: 600))
        #expect(!Staleness.isStale(lastSuccess: now.addingTimeInterval(-599), now: now, maxAge: 600))
        #expect(Staleness.isStale(lastSuccess: now.addingTimeInterval(-601), now: now, maxAge: 600))
    }
}
