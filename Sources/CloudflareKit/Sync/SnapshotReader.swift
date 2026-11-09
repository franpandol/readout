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
    public struct R2StorageRow: Sendable, Equatable { public let bucket: String, payloadBytes: Int64, metadataBytes: Int64, objectCount: Int64 }
    public struct SubscriptionRow: Sendable, Equatable {
        public let id: String, name: String, price: Double, currency: String, frequency: String, state: String, periodEnd: String?
    }
    public struct InvoiceRow: Sendable, Equatable {
        public let id: String, occurredAt: String, amount: Double, currency: String, status: String
    }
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
    public let usage: [UsageValue]
    public let dailySeries: [DailyPoint]
    public let r2Storage: [R2StorageRow]
    public let subscriptions: [SubscriptionRow]
    public let invoices: [InvoiceRow]
    /// Workers AI, today (UTC): per model (most neurons first), by request source / tag / error code, and hourly.
    public let aiModels: [AIUsage]
    public let aiSources: [AIBreakdown]
    public let aiTags: [AIBreakdown]
    public let aiErrors: [AIBreakdown]
    public let aiHourly: [AIHourly]

    public func usage(_ source: String, _ metric: String, _ window: String) -> Double? {
        usage.first { $0.source == source && $0.metric == metric && $0.window == window }?.value
    }

    /// Estimate only: list-price model, not an invoice.
    public func costEstimate(prices: PriceTable = .default) -> CostEstimate {
        CostEstimator.estimate(
            subscriptions: subscriptions,
            r2StorageBytes: r2Storage.reduce(0) { $0 + $1.payloadBytes + $1.metadataBytes },
            r2ClassAOps: Int64(usage("r2", "ops_class_a", "mtd") ?? 0),
            r2ClassBOps: Int64(usage("r2", "ops_class_b", "mtd") ?? 0),
            prices: prices)
    }

    public func nextInvoice() -> NextInvoice? { CostEstimator.nextInvoice(invoices: invoices) }

    /// The bucket list API omits non-default jurisdictions; storage analytics includes them.
    public var r2BucketCount: Int { Set(r2Buckets.map(\.name)).union(r2Storage.map(\.bucket)).count }

    public init(
        account: Account?, zones: [ZoneRow], workers: [WorkerRow], sections: [String: Section],
        lastRun: SyncRun?, lastSuccess: SyncRun?,
        pages: [PageRow] = [], tunnels: [TunnelRow] = [], r2Buckets: [R2Row] = [],
        d1Databases: [D1Row] = [], kvNamespaces: [KVRow] = [],
        usage: [UsageValue] = [], dailySeries: [DailyPoint] = [], r2Storage: [R2StorageRow] = [],
        subscriptions: [SubscriptionRow] = [], invoices: [InvoiceRow] = [],
        aiModels: [AIUsage] = [], aiSources: [AIBreakdown] = [], aiTags: [AIBreakdown] = [],
        aiErrors: [AIBreakdown] = [], aiHourly: [AIHourly] = []
    ) {
        self.account = account; self.zones = zones; self.workers = workers; self.sections = sections
        self.lastRun = lastRun; self.lastSuccess = lastSuccess
        self.pages = pages; self.tunnels = tunnels; self.r2Buckets = r2Buckets
        self.d1Databases = d1Databases; self.kvNamespaces = kvNamespaces
        self.usage = usage; self.dailySeries = dailySeries; self.r2Storage = r2Storage
        self.subscriptions = subscriptions; self.invoices = invoices
        self.aiModels = aiModels; self.aiSources = aiSources; self.aiTags = aiTags
        self.aiErrors = aiErrors; self.aiHourly = aiHourly
    }
}

public enum SnapshotError: Error, CustomStringConvertible, Sendable, Equatable {
    /// The database predates the schema this build reads; `Migrator.migrate` can upgrade it.
    case schemaOutdated(found: Int, required: Int)
    /// The database was written by a newer build.
    case schemaNewer(found: Int, supported: Int)

    public var description: String {
        switch self {
        case .schemaOutdated(let f, let r): "Database schema v\(f) is older than v\(r). Run `cfsync migrate`."
        case .schemaNewer(let f, let s): "Database schema v\(f) is newer than supported v\(s). Update the app."
        }
    }
}

/// What the menu bar app uses: a pure read of the local database.
public struct SnapshotReader: Sendable {
    let db: SQLiteDatabase
    public init(db: SQLiteDatabase) { self.db = db }

    public func read() throws -> Snapshot {
        let version = try db.userVersion(), required = Migrator.migrations.count
        if version < required { throw SnapshotError.schemaOutdated(found: version, required: required) }
        if version > required { throw SnapshotError.schemaNewer(found: version, supported: required) }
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
        let usage = try db.query("SELECT source,metric,span,value FROM usage_windows").compactMap { r -> UsageValue? in
            guard let s = r.text("source"), let m = r.text("metric"), let w = r.text("span"), let v = r.real("value") else { return nil }
            return UsageValue(source: s, metric: m, window: w, value: v)
        }
        let daily = try db.query("SELECT date,source,metric,value FROM usage_daily ORDER BY date").compactMap { r -> DailyPoint? in
            guard let d = r.text("date"), let s = r.text("source"), let m = r.text("metric"), let v = r.real("value") else { return nil }
            return DailyPoint(date: d, source: s, metric: m, value: v)
        }
        let r2s = try db.query("SELECT bucket,payload_bytes,metadata_bytes,objects FROM r2_storage ORDER BY bucket").compactMap { r -> Snapshot.R2StorageRow? in
            guard let b = r.text("bucket") else { return nil }
            return .init(bucket: b, payloadBytes: r.int("payload_bytes") ?? 0, metadataBytes: r.int("metadata_bytes") ?? 0, objectCount: r.int("objects") ?? 0)
        }
        let subs = try db.query("SELECT id,name,price,currency,frequency,state,period_end FROM subscriptions ORDER BY name").compactMap { r -> Snapshot.SubscriptionRow? in
            guard let id = r.text("id"), let n = r.text("name") else { return nil }
            return .init(id: id, name: n, price: r.real("price") ?? 0, currency: r.text("currency") ?? "USD",
                         frequency: r.text("frequency") ?? "monthly", state: r.text("state") ?? "", periodEnd: r.text("period_end"))
        }
        let invs = try db.query("SELECT id,occurred_at,amount,currency,status FROM invoices ORDER BY occurred_at DESC").compactMap { r -> Snapshot.InvoiceRow? in
            guard let id = r.text("id"), let t = r.text("occurred_at") else { return nil }
            return .init(id: id, occurredAt: t, amount: r.real("amount") ?? 0, currency: r.text("currency") ?? "USD", status: r.text("status") ?? "")
        }
        let aiModels = try db.query("SELECT model,neurons,requests,input_tokens,output_tokens,inference_ms FROM ai_models ORDER BY neurons DESC, model").compactMap { r -> AIUsage? in
            r.text("model").map {
                AIUsage(model: $0, neurons: r.real("neurons") ?? 0, requests: r.int("requests") ?? 0, inputTokens: r.int("input_tokens") ?? 0,
                        outputTokens: r.int("output_tokens") ?? 0, inferenceMs: r.int("inference_ms") ?? 0)
            }
        }
        func breakdown(_ kind: String, order: String) throws -> [AIBreakdown] {
            try db.query("SELECT key,neurons,requests FROM ai_breakdown WHERE kind = ? ORDER BY \(order), key", [.text(kind)]).compactMap { r in
                r.text("key").map { AIBreakdown(key: $0, neurons: r.real("neurons") ?? 0, requests: r.int("requests") ?? 0) }
            }
        }
        let aiHourly = try db.query("SELECT hour,neurons FROM ai_hourly ORDER BY hour").compactMap { r -> AIHourly? in
            r.text("hour").map { AIHourly(hour: $0, neurons: r.real("neurons") ?? 0) }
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
                        pages: pages, tunnels: tunnels, r2Buckets: r2, d1Databases: d1, kvNamespaces: kv,
                        usage: usage, dailySeries: daily, r2Storage: r2s, subscriptions: subs, invoices: invs,
                        aiModels: aiModels, aiSources: try breakdown("source", order: "neurons DESC"),
                        aiTags: try breakdown("tag", order: "neurons DESC"), aiErrors: try breakdown("error", order: "requests DESC"),
                        aiHourly: aiHourly)
    }
}
