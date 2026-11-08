import Foundation

public struct Snapshot: Sendable {
    public struct Account: Sendable, Equatable { public let id: String, name: String, type: String? }
    public struct ZoneRow: Sendable, Equatable { public let id: String, name: String, status: String, paused: Bool, plan: String? }
    public struct WorkerRow: Sendable, Equatable { public let name: String, modifiedOn: String? }
    public struct PageRow: Sendable, Equatable {
        public let name: String, subdomain: String?, deploymentStatus: String?, deploymentEnvironment: String?
        public let deploymentURL: String?, deploymentAt: String?
    }
    public struct TunnelRow: Sendable, Equatable { public let id: String, name: String, status: String }
    public struct R2Row: Sendable, Equatable { public let name: String, createdAt: String? }
    public struct D1Row: Sendable, Equatable { public let id: String, name: String, fileSize: Int64?, numTables: Int? }
    public struct KVRow: Sendable, Equatable { public let id: String, title: String }
    public struct Section: Sendable, Equatable { public let ok: Bool, error: String?, updatedAt: Date }

    public let account: Account?
    public let zones: [ZoneRow]
    public let workers: [WorkerRow]
    public let sections: [String: Section]
    public let lastRun: SyncRun?
    public let lastSuccess: SyncRun?
    public let pages: [PageRow]
    public let tunnels: [TunnelRow]
    public let r2Buckets: [R2Row]
    public let d1Databases: [D1Row]
    public let kvNamespaces: [KVRow]

    public init(
        account: Account?, zones: [ZoneRow], workers: [WorkerRow], sections: [String: Section],
        lastRun: SyncRun?, lastSuccess: SyncRun?,
        pages: [PageRow] = [], tunnels: [TunnelRow] = [], r2Buckets: [R2Row] = [],
        d1Databases: [D1Row] = [], kvNamespaces: [KVRow] = []
    ) {
        self.account = account; self.zones = zones; self.workers = workers; self.sections = sections
        self.lastRun = lastRun; self.lastSuccess = lastSuccess
        self.pages = pages; self.tunnels = tunnels; self.r2Buckets = r2Buckets
        self.d1Databases = d1Databases; self.kvNamespaces = kvNamespaces
    }
}

/// What the menu bar app uses: a pure read of the local database.
public struct SnapshotReader: Sendable {
    let db: SQLiteDatabase
    public init(db: SQLiteDatabase) { self.db = db }

    public func read() throws -> Snapshot {
        let account = try db.query("SELECT id,name,type FROM account LIMIT 1").first.flatMap { r -> Snapshot.Account? in
            guard let id = r.text("id"), let name = r.text("name") else { return nil }
            return .init(id: id, name: name, type: r.text("type"))
        }
        let zones = try db.query("SELECT id,name,status,paused,plan FROM zones ORDER BY name").compactMap { r -> Snapshot.ZoneRow? in
            guard let id = r.text("id"), let name = r.text("name"), let st = r.text("status") else { return nil }
            return .init(id: id, name: name, status: st, paused: r.int("paused") == 1, plan: r.text("plan"))
        }
        let workers = try db.query("SELECT name,modified_on FROM workers ORDER BY name").compactMap { r -> Snapshot.WorkerRow? in
            r.text("name").map { .init(name: $0, modifiedOn: r.text("modified_on")) }
        }
        let pages = try db.query("SELECT * FROM pages_projects ORDER BY name").compactMap { r -> Snapshot.PageRow? in
            r.text("name").map {
                .init(name: $0, subdomain: r.text("subdomain"), deploymentStatus: r.text("deploy_status"),
                      deploymentEnvironment: r.text("deploy_env"), deploymentURL: r.text("deploy_url"), deploymentAt: r.text("deploy_at"))
            }
        }
        let tunnels = try db.query("SELECT id,name,status FROM tunnels ORDER BY name").compactMap { r -> Snapshot.TunnelRow? in
            guard let id = r.text("id"), let n = r.text("name"), let s = r.text("status") else { return nil }
            return .init(id: id, name: n, status: s)
        }
        let r2 = try db.query("SELECT name,created_at FROM r2_buckets ORDER BY name").compactMap { r -> Snapshot.R2Row? in
            r.text("name").map { .init(name: $0, createdAt: r.text("created_at")) }
        }
        let d1 = try db.query("SELECT id,name,file_size,num_tables FROM d1_databases ORDER BY name").compactMap { r -> Snapshot.D1Row? in
            guard let id = r.text("id"), let n = r.text("name") else { return nil }
            return .init(id: id, name: n, fileSize: r.int("file_size"), numTables: r.int("num_tables").map { Int($0) })
        }
        let kv = try db.query("SELECT id,title FROM kv_namespaces ORDER BY title").compactMap { r -> Snapshot.KVRow? in
            guard let id = r.text("id"), let t = r.text("title") else { return nil }
            return .init(id: id, title: t)
        }
        var sections: [String: Snapshot.Section] = [:]
        for r in try db.query("SELECT section,ok,error,updated_at FROM section_status") {
            if let s = r.text("section"), let ok = r.int("ok"), let t = r.real("updated_at") {
                sections[s] = .init(ok: ok == 1, error: r.text("error"), updatedAt: Date(timeIntervalSince1970: t))
            }
        }
        let store = SyncRunStore(db: db)
        return Snapshot(account: account, zones: zones, workers: workers, sections: sections,
                        lastRun: try store.latest(), lastSuccess: try store.lastSuccess(),
                        pages: pages, tunnels: tunnels, r2Buckets: r2, d1Databases: d1, kvNamespaces: kv)
    }
}
