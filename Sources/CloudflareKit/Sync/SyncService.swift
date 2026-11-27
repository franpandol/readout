import Foundation
import os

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
/// - A failing section keeps its previous rows and records the error; other sections still update.
/// - Heavier sections (GraphQL usage, billing) are throttled: skipped while their last success is
///   fresh. A failed section is never throttled, so it retries on the next run.
public struct SyncService: Sendable {
    public static let defaultThrottle: [String: TimeInterval] = [
        "traffic": 15 * 60, "workers_usage": 15 * 60, "r2_usage": 15 * 60, "billing": 6 * 3600,
        "workers_ai": 5 * 60,   // short: the user watches this one near the daily limit
    ]

    let client: CloudflareClient
    let db: SQLiteDatabase
    let now: @Sendable () -> Date
    let throttle: [String: TimeInterval]

    public init(
        client: CloudflareClient, db: SQLiteDatabase,
        now: @escaping @Sendable () -> Date = { Date() },
        throttle: [String: TimeInterval] = SyncService.defaultThrottle
    ) {
        self.client = client
        self.db = db
        self.now = now
        self.throttle = throttle
    }

    /// `nil` inside a successful result means "skipped (still fresh)".
    private typealias Outcome<T> = Result<T?, Error>

    private struct Billing: Sendable { let subscriptions: [Subscription]; let invoices: [Invoice] }
    private struct R2Usage: Sendable { let storage: [R2StorageUsage]; let ops: [R2OperationUsage] }
    private struct WorkersUsage: Sendable { let daily: [WorkerUsage]; let last24h: [WorkerUsage] }
    private struct Traffic: Sendable { let daily: [TrafficPoint]; let hourly: [TrafficPoint] }

    public func run(accountID: String, force: Bool = false) async -> SyncSummary {
        let started = now()
        let dueBilling = force || !isFresh("billing", at: started)
        let dueWorkers = force || !isFresh("workers_usage", at: started)
        let dueR2 = force || !isFresh("r2_usage", at: started)
        let dueTraffic = force || !isFresh("traffic", at: started)
        let dueAI = force || !isFresh("workers_ai", at: started)
        let monthStart = Self.utc.date(from: Self.utc.dateComponents([.year, .month], from: started))!
        let weekAgo = Self.utc.date(byAdding: .day, value: -13, to: started)!
        let dayAgo = started.addingTimeInterval(-86_400)
        let since = min(monthStart, weekAgo)
        let due = [("billing", dueBilling), ("workers_usage", dueWorkers), ("r2_usage", dueR2),
                   ("traffic", dueTraffic), ("workers_ai", dueAI)].filter(\.1).map(\.0)
        Log.sync.info("sync started (force: \(force, privacy: .public)); throttled sections due: \(due.joined(separator: ","), privacy: .public)")

        async let account = capture { try await client.account(id: accountID) }
        async let zones = capture { try await client.zones(accountID: accountID) }
        async let workers = capture { try await client.workers(accountID: accountID) }
        async let pages = capture { try await client.pagesProjects(accountID: accountID) }
        async let tunnels = capture { try await client.tunnels(accountID: accountID) }
        async let r2 = capture { try await client.r2Buckets(accountID: accountID) }
        async let d1 = capture { try await client.d1Databases(accountID: accountID) }
        async let kv = capture { try await client.kvNamespaces(accountID: accountID) }
        async let billing: Outcome<Billing> = capture(if: dueBilling) {
            Billing(subscriptions: try await client.subscriptions(accountID: accountID),
                    invoices: try await client.invoices(accountID: accountID))
        }
        async let workersUsage: Outcome<WorkersUsage> = capture(if: dueWorkers) {
            WorkersUsage(daily: try await client.workersDaily(accountID: accountID, since: since, until: started),
                         last24h: try await client.workersTotals(accountID: accountID, from: dayAgo, to: started))
        }
        async let r2Usage: Outcome<R2Usage> = capture(if: dueR2) {
            R2Usage(storage: try await client.r2Storage(accountID: accountID, from: started.addingTimeInterval(-172_800), to: started),
                    ops: try await client.r2Operations(accountID: accountID, from: monthStart, to: started))
        }
        let todayStart = Self.utc.startOfDay(for: started)
        let aiSince = Self.utc.date(byAdding: .day, value: -13, to: todayStart)!
        async let aiUsage: Outcome<AIStats> = capture(if: dueAI) {
            try await client.workersAIStats(accountID: accountID, since: aiSince, from: todayStart, to: started)
        }
        let (a, z, w, p, t, r, d, k) = await (account, zones, workers, pages, tunnels, r2, d1, kv)
        let (b, wu, ru, ai) = await (billing, workersUsage, r2Usage, aiUsage)

        // Traffic needs the zone list: take it from this run, or from the previous run if zones failed.
        let zoneIDs: [String]
        if case .success(let list?) = z { zoneIDs = list.map(\.id) } else { zoneIDs = storedZoneIDs() }
        let traffic: Outcome<Traffic> = await capture(if: dueTraffic) {
            Traffic(daily: try await client.zoneTrafficDaily(zoneIDs: zoneIDs, since: since),
                    hourly: try await client.zoneTrafficHourly(zoneIDs: zoneIDs, from: dayAgo, to: started))
        }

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
                try write("billing", b, &failures, ts) { x in
                    try replace("subscriptions", x.subscriptions) { s in
                        ("INSERT INTO subscriptions (id,name,price,currency,frequency,state,period_end,updated_at) VALUES (?,?,?,?,?,?,?,?)",
                         [.text(s.id), .text(s.ratePlan?.publicName ?? "Subscription"), .real(s.price ?? 0),
                          .text(s.currency ?? "USD"), .text(s.frequency ?? "monthly"), .text(s.state ?? ""),
                          opt(s.currentPeriodEnd), .real(ts)])
                    }
                    try replace("invoices", x.invoices) { i in
                        ("INSERT INTO invoices (id,occurred_at,amount,currency,status,updated_at) VALUES (?,?,?,?,?,?)",
                         [.text(i.id), .text(i.occurredAt), .real(i.amountToPay), .text(i.currency ?? "usd"),
                          .text(i.status ?? ""), .real(ts)])
                    }
                }
                try write("traffic", traffic, &failures, ts) { x in
                    let v = UsageAggregator.windows(now: started, dailyTraffic: x.daily, hourlyTraffic: x.hourly,
                                                    workersDaily: [], workers24h: [], r2Ops: [])
                    try storeWindows(v, source: "http", ts)
                    let series = UsageAggregator.dailySeries(now: started, dailyTraffic: x.daily)
                    try db.execute("DELETE FROM usage_daily WHERE source = 'http'")
                    for point in series {
                        try db.execute("INSERT INTO usage_daily (date,source,metric,value) VALUES (?,?,?,?)",
                                       [.text(point.date), .text(point.source), .text(point.metric), .real(point.value)])
                    }
                }
                try write("workers_usage", wu, &failures, ts) { x in
                    let v = UsageAggregator.windows(now: started, dailyTraffic: [], hourlyTraffic: [],
                                                    workersDaily: x.daily, workers24h: x.last24h, r2Ops: [])
                    try storeWindows(v, source: "workers", ts)
                }
                try write("workers_ai", ai, &failures, ts) { x in
                    try storeWindows(UsageAggregator.aiWindows(x), source: "ai", ts)
                    try replace("ai_models", x.models.sorted { $0.neurons > $1.neurons }) { m in
                        ("INSERT OR REPLACE INTO ai_models (model,neurons,requests,input_tokens,output_tokens,inference_ms,updated_at) VALUES (?,?,?,?,?,?,?)",
                         [.text(m.model), .real(m.neurons), .int(m.requests), .int(m.inputTokens), .int(m.outputTokens), .int(m.inferenceMs), .real(ts)])
                    }
                    try db.execute("DELETE FROM ai_breakdown")
                    for (kind, rows) in [("source", x.sources), ("tag", x.tags), ("error", x.errors)] {
                        for r in rows {
                            try db.execute("INSERT OR REPLACE INTO ai_breakdown (kind,key,neurons,requests,updated_at) VALUES (?,?,?,?,?)",
                                           [.text(kind), .text(r.key), .real(r.neurons), .int(r.requests), .real(ts)])
                        }
                    }
                    try replace("ai_hourly", x.hourly) { h in
                        ("INSERT OR REPLACE INTO ai_hourly (hour,neurons,updated_at) VALUES (?,?,?)", [.text(h.hour), .real(h.neurons), .real(ts)])
                    }
                    try db.execute("DELETE FROM usage_daily WHERE source = 'ai'")
                    for point in UsageAggregator.aiDailySeries(now: started, x.daily) {
                        try db.execute("INSERT INTO usage_daily (date,source,metric,value) VALUES (?,?,?,?)",
                                       [.text(point.date), .text(point.source), .text(point.metric), .real(point.value)])
                    }
                }
                try write("r2_usage", ru, &failures, ts) { x in
                    let v = UsageAggregator.windows(now: started, dailyTraffic: [], hourlyTraffic: [],
                                                    workersDaily: [], workers24h: [], r2Ops: x.ops)
                    try storeWindows(v, source: "r2", ts)
                    try replace("r2_storage", x.storage) { s in
                        ("INSERT INTO r2_storage (bucket,payload_bytes,metadata_bytes,objects,updated_at) VALUES (?,?,?,?,?)",
                         [.text(s.bucket), .int(s.payloadBytes), .int(s.metadataBytes), .int(s.objectCount), .real(ts)])
                    }
                }
            }
        } catch {
            failures["database"] = String(describing: error)
        }

        let error = failures.isEmpty ? nil
            : failures.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: " | ")
        let finished = now()
        try? SyncRunStore(db: db).record(startedAt: started, finishedAt: finished, error: error)
        for (section, message) in failures.sorted(by: { $0.key < $1.key }) {
            Log.sync.error("section \(section, privacy: .public) failed: \(message, privacy: .public)")
        }
        let seconds = finished.timeIntervalSince(started)
        Log.sync.notice("sync finished in \(seconds, format: .fixed(precision: 2), privacy: .public)s with \(failures.count, privacy: .public) failed section(s)")
        return SyncSummary(failures: failures)
    }

    // MARK: helpers

    private static var utc: Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }

    private func capture<T: Sendable>(_ body: @Sendable () async throws -> T) async -> Outcome<T> {
        do { return .success(try await body()) } catch { return .failure(error) }
    }

    private func capture<T: Sendable>(if due: Bool, _ body: @Sendable () async throws -> T) async -> Outcome<T> {
        guard due else { return .success(nil) }
        return await capture(body)
    }

    /// True when the section last succeeded within its throttle interval.
    private func isFresh(_ section: String, at time: Date) -> Bool {
        guard let interval = throttle[section],
              let row = try? db.query("SELECT ok, updated_at FROM section_status WHERE section = ?", [.text(section)]).first,
              row.int("ok") == 1, let updated = row.real("updated_at") else { return false }
        return time.timeIntervalSince1970 - updated < interval
    }

    private func storedZoneIDs() -> [String] {
        ((try? db.query("SELECT id FROM zones")) ?? []).compactMap { $0.text("id") }
    }

    private func storeWindows(_ values: [UsageValue], source: String, _ ts: Double) throws {
        try db.execute("DELETE FROM usage_windows WHERE source = ?", [.text(source)])
        for v in values where v.source == source {
            try db.execute("INSERT INTO usage_windows (source,metric,span,value,updated_at) VALUES (?,?,?,?,?)",
                           [.text(v.source), .text(v.metric), .text(v.window), .real(v.value), .real(ts)])
        }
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
        _ section: String, _ result: Outcome<T>, _ failures: inout [String: String], _ ts: Double,
        _ apply: (T) throws -> Void
    ) throws {
        switch result {
        case .success(let value?):
            try apply(value)
            try setStatus(section, ok: true, error: nil, ts)
        case .success(nil):
            break   // throttled: keep previous rows and status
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
