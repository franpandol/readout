import Testing
import Foundation
@testable import CloudflareKit

@Suite struct Phase2SyncTests {
    static let info = #","result_info":{"page":1,"per_page":50,"total_pages":1}"#
    static func list(_ items: String) -> StubResponse { .json(#"{"success":true,"errors":[],"result":[\#(items)]\#(info)}"#) }

    static func route(_ req: URLRequest, tunnels: StubResponse? = nil) -> StubResponse {
        Phase3SyncTests.extraRoute(req) ?? resourceRoute(req, tunnels: tunnels) ?? SyncServiceTests.baseRoute(req)
    }

    static func resourceRoute(_ req: URLRequest, tunnels: StubResponse? = nil) -> StubResponse? {
        let path = req.url!.path
        switch true {
        case path.hasSuffix("/pages/projects"):
            return list(#"{"id":"p1","name":"site","subdomain":"site.pages.dev","latest_deployment":{"id":"d1","environment":"production","url":"https://x.pages.dev","created_on":"2026-09-28T22:04:00Z","latest_stage":{"name":"deploy","status":"success"}}}"#)
        case path.hasSuffix("/cfd_tunnel"):
            return tunnels ?? list(#"{"id":"t1","name":"home","status":"healthy"}"#)
        case path.hasSuffix("/r2/buckets"):
            return .json(#"{"success":true,"errors":[],"result":{"buckets":[{"name":"media","creation_date":"2026-01-01T00:00:00Z"}]}}"#)
        case path.hasSuffix("/d1/database"):
            return list(#"{"uuid":"u1","name":"app","file_size":2048,"num_tables":2}"#)
        case path.hasSuffix("/storage/kv/namespaces"):
            return list(#"{"id":"k1","title":"CACHE"}"#)
        default:
            return nil
        }
    }

    private func makeDB() throws -> SQLiteDatabase {
        let db = try SQLiteDatabase(path: ":memory:"); try Migrator.migrate(db); return db
    }

    @Test func syncStoresAllResourceSections() async throws {
        let db = try makeDB()
        let summary = await SyncService(client: makeStubbedClient { Self.route($0) }, db: db).run(accountID: "acc1")
        #expect(summary.success, "\(summary.failures)")
        let snap = try SnapshotReader(db: db).read()
        #expect(snap.pages.map(\.name) == ["site"])
        #expect(snap.pages[0].deploymentStatus == "success")
        #expect(snap.pages[0].deploymentEnvironment == "production")
        #expect(snap.tunnels.map(\.status) == ["healthy"])
        #expect(snap.r2Buckets.map(\.name) == ["media"])
        #expect(snap.d1Databases.first?.fileSize == 2048)
        #expect(snap.kvNamespaces.map(\.title) == ["CACHE"])
        #expect(snap.sections.keys.sorted() == ["account", "billing", "d1", "kv", "pages", "r2", "r2_usage", "traffic", "tunnels", "workers", "workers_ai", "workers_usage", "zones"])
    }

    @Test func tunnelPermissionFailureIsIsolated() async throws {
        let db = try makeDB()
        let denied = StubResponse.json(#"{"success":false,"errors":[{"message":"Authentication error"}]}"#, status: 403)
        let summary = await SyncService(client: makeStubbedClient { Self.route($0, tunnels: denied) }, db: db).run(accountID: "acc1")
        #expect(summary.failures.keys.sorted() == ["tunnels"])
        let snap = try SnapshotReader(db: db).read()
        #expect(snap.pages.count == 1 && snap.r2Buckets.count == 1)
        #expect(snap.sections["tunnels"]?.error?.contains("/cfd_tunnel") == true)
    }

    @Test func attentionItemsFlagDownTunnelsAndFailedDeployments() {
        let now = Date(timeIntervalSince1970: 1_000)
        let run = SyncRun(startedAt: now, finishedAt: now, success: true, error: nil)
        let snap = Snapshot(
            account: nil, zones: [], workers: [], sections: [:], lastRun: run, lastSuccess: run,
            pages: [.init(name: "site", subdomain: nil, deploymentStatus: "failure", deploymentEnvironment: "production", deploymentURL: nil, deploymentAt: nil),
                    .init(name: "ok", subdomain: nil, deploymentStatus: "success", deploymentEnvironment: "production", deploymentURL: nil, deploymentAt: nil)],
            tunnels: [.init(id: "1", name: "home", status: "down"), .init(id: "2", name: "lab", status: "degraded"),
                      .init(id: "3", name: "ok", status: "healthy"), .init(id: "4", name: "idle", status: "inactive")])
        let s = StatusSummary.make(snapshot: snap, now: now, maxAge: 900)
        #expect(s.state == .warning)
        #expect(s.issues.count == 3)
        #expect(s.issues.contains { $0.contains("home") && $0.contains("down") })
        #expect(s.issues.contains { $0.contains("site") })
        #expect(!s.issues.contains { $0.contains("idle") })
    }

    @Test func noIssuesWhenEverythingHealthy() {
        let now = Date(timeIntervalSince1970: 1_000)
        let run = SyncRun(startedAt: now, finishedAt: now, success: true, error: nil)
        let snap = Snapshot(account: nil, zones: [], workers: [], sections: [:], lastRun: run, lastSuccess: run,
                            tunnels: [.init(id: "1", name: "home", status: "healthy")])
        let s = StatusSummary.make(snapshot: snap, now: now, maxAge: 900)
        #expect(s.state == .ok && s.issues.isEmpty)
    }
}
