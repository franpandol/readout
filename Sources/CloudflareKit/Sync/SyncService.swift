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
        let (a, z, w) = await (account, zones, workers)

        var failures: [String: String] = [:]
        let ts = Double(started.timeIntervalSince1970)
        do {
            try db.transaction {
                try write("account", a, &failures, ts) { info in
                    try db.execute("DELETE FROM account")
                    try db.execute("INSERT INTO account (id,name,type,updated_at) VALUES (?,?,?,?)",
                                   [.text(info.id), .text(info.name), info.type.map { .text($0) } ?? .null, .real(ts)])
                }
                try write("zones", z, &failures, ts) { list in
                    try db.execute("DELETE FROM zones")
                    for x in list {
                        try db.execute("INSERT INTO zones (id,name,status,paused,plan,updated_at) VALUES (?,?,?,?,?,?)",
                                       [.text(x.id), .text(x.name), .text(x.status),
                                        .int(x.paused == true ? 1 : 0), x.plan.map { .text($0.name) } ?? .null, .real(ts)])
                    }
                }
                try write("workers", w, &failures, ts) { list in
                    try db.execute("DELETE FROM workers")
                    for x in list {
                        try db.execute("INSERT INTO workers (name,modified_on,updated_at) VALUES (?,?,?)",
                                       [.text(x.id), x.modifiedOn.map { .text($0) } ?? .null, .real(ts)])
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
                       [.text(section), .int(ok ? 1 : 0), error.map { .text($0) } ?? .null, .real(ts)])
    }
}
