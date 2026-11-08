import Foundation

public struct SyncSummary: Sendable {
    public let failures: [String: String]
    public var success: Bool { failures.isEmpty }
}

public enum AccountResolver {
    public static func resolve(configured: String?, client: CloudflareClient) async throws -> String {
        if let configured { return configured }
        let all = try await client.accounts()
        guard all.count == 1, let only = all.first else { throw APIError.ambiguousAccount(count: all.count) }
        return only.id
    }
}

/// Fetches every section concurrently, then writes results in one transaction.
/// A failing section keeps its previous rows and records the error; other sections still update.
public struct SyncService: Sendable {
    let client: CloudflareClient
    let db: SQLiteDatabase
    let now: @Sendable () -> Date

    public init(client: CloudflareClient, db: SQLiteDatabase, now: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client
        self.db = db
        self.now = now
    }

    public func run(accountID: String) async -> SyncSummary {
        let started = now()
        async let account = capture { try await client.account(id: accountID) }
        async let zones = capture { try await client.zones(accountID: accountID) }
        async let workers = capture { try await client.workers(accountID: accountID) }
        async let pages = capture { try await client.pagesProjects(accountID: accountID) }
        async let tunnels = capture { try await client.tunnels(accountID: accountID) }
        async let r2 = capture { try await client.r2Buckets(accountID: accountID) }
        async let d1 = capture { try await client.d1Databases(accountID: accountID) }
        async let kv = capture { try await client.kvNamespaces(accountID: accountID) }
        let (a, z, w, p, t, r, d, k) = await (account, zones, workers, pages, tunnels, r2, d1, kv)

        var failures: [String: String] = [:]
        let ts = started.timeIntervalSince1970
        do {
            try db.transaction {
                try write("account", a, &failures, ts) { info in
                    try replace("account", [info]) { x in
                        ("INSERT INTO account (id,name,type,updated_at) VALUES (?,?,?,?)",
                         [.text(x.id), .text(x.name), opt(x.type), .real(ts)])
                    }
                }
                try write("zones", z, &failures, ts) { list in
                    try replace("zones", list) { x in
                        ("INSERT INTO zones (id,name,status,paused,plan,updated_at) VALUES (?,?,?,?,?,?)",
                         [.text(x.id), .text(x.name), .text(x.status), .int(x.paused == true ? 1 : 0), opt(x.plan?.name), .real(ts)])
                    }
                }
                try write("workers", w, &failures, ts) { list in
                    try replace("workers", list) { x in
                        ("INSERT INTO workers (name,modified_on,updated_at) VALUES (?,?,?)",
                         [.text(x.id), opt(x.modifiedOn), .real(ts)])
                    }
                }
                try write("pages", p, &failures, ts) { list in
                    try replace("pages_projects", list) { x in
                        let d = x.latestDeployment
                        return ("INSERT INTO pages_projects (name,subdomain,deploy_status,deploy_env,deploy_url,deploy_at,updated_at) VALUES (?,?,?,?,?,?,?)",
                                [.text(x.name), opt(x.subdomain), opt(d?.latestStage?.status), opt(d?.environment),
                                 opt(d?.url), opt(d?.createdOn), .real(ts)])
                    }
                }
                try write("tunnels", t, &failures, ts) { list in
                    try replace("tunnels", list) { x in
                        ("INSERT INTO tunnels (id,name,status,updated_at) VALUES (?,?,?,?)",
                         [.text(x.id), .text(x.name), .text(x.status), .real(ts)])
                    }
                }
                try write("r2", r, &failures, ts) { list in
                    try replace("r2_buckets", list) { x in
                        ("INSERT INTO r2_buckets (name,created_at,updated_at) VALUES (?,?,?)",
                         [.text(x.name), opt(x.creationDate), .real(ts)])
                    }
                }
                try write("d1", d, &failures, ts) { list in
                    try replace("d1_databases", list) { x in
                        ("INSERT INTO d1_databases (id,name,file_size,num_tables,updated_at) VALUES (?,?,?,?,?)",
                         [.text(x.uuid), .text(x.name), x.fileSize.map { .int($0) } ?? .null,
                          x.numTables.map { .int(Int64($0)) } ?? .null, .real(ts)])
                    }
                }
                try write("kv", k, &failures, ts) { list in
                    try replace("kv_namespaces", list) { x in
                        ("INSERT INTO kv_namespaces (id,title,updated_at) VALUES (?,?,?)",
                         [.text(x.id), .text(x.title), .real(ts)])
                    }
                }
            }
        } catch {
            failures["database"] = String(describing: error)
        }

        let error = failures.isEmpty ? nil
            : failures.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: " | ")
        try? SyncRunStore(db: db).record(startedAt: started, finishedAt: now(), error: error)
        return SyncSummary(failures: failures)
    }

    private func capture<T: Sendable>(_ body: @Sendable () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await body()) } catch { return .failure(error) }
    }

    private func opt(_ value: String?) -> SQLiteValue { value.map { .text($0) } ?? .null }

    /// Replace a table's contents with the given rows. `table` is always a compile-time literal.
    private func replace<T>(_ table: String, _ rows: [T], _ insert: (T) -> (String, [SQLiteValue])) throws {
        try db.execute("DELETE FROM \(table)")
        for row in rows {
            let (sql, params) = insert(row)
            try db.execute(sql, params)
        }
    }

    private func write<T>(
        _ section: String, _ result: Result<T, Error>, _ failures: inout [String: String], _ ts: Double,
        _ apply: (T) throws -> Void
    ) throws {
        switch result {
        case .success(let value):
            try apply(value)
            try setStatus(section, ok: true, error: nil, ts)
        case .failure(let error):
            failures[section] = String(describing: error)
            try setStatus(section, ok: false, error: String(describing: error), ts)
        }
    }

    private func setStatus(_ section: String, ok: Bool, error: String?, _ ts: Double) throws {
        try db.execute("INSERT OR REPLACE INTO section_status (section,ok,error,updated_at) VALUES (?,?,?,?)",
                       [.text(section), .int(ok ? 1 : 0), opt(error), .real(ts)])
    }
}
