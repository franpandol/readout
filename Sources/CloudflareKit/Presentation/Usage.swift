import Foundation

public struct UsageValue: Sendable, Equatable {
    public let source: String   // http, workers, r2
    public let metric: String   // requests, errors, bytes, cpu_ms, ops_class_a, ops_class_b
    public let window: String   // 24h, 7d, mtd
    public let value: Double
}

public struct DailyPoint: Sendable, Equatable {
    public let date: String
    public let source: String
    public let metric: String
    public let value: Double
}

public enum R2ActionClass: Sendable {
    case a, b, free

    private static let classBActions: Set<String> = [
        "HeadBucket", "HeadObject", "GetObject", "UsageSummary", "GetBucketEncryption", "GetBucketLocation",
        "GetBucketCors", "GetBucketLifecycleConfiguration",
    ]
    private static let freeActions: Set<String> = ["DeleteObject", "DeleteBucket", "DeleteObjects", "AbortMultipartUpload"]

    /// Unknown actions are priced as Class A, the more expensive tier.
    public static func classify(_ action: String) -> R2ActionClass {
        if freeActions.contains(action) { return .free }
        if classBActions.contains(action) { return .b }
        return .a
    }
}

/// Human wording for Workers AI error codes shown in the popover.
public enum AIErrorText {
    public static func describe(code: String) -> String {
        code == "4006" ? "daily allowance used up" : "error \(code)"
    }

    /// "20 failed: daily allowance used up ×19, error 5018 ×1", most frequent first; nil when nothing failed.
    public static func summary(_ errors: [AIBreakdown], limit: Int = 3) -> String? {
        let total = errors.reduce(0) { $0 + $1.requests }
        guard total > 0 else { return nil }
        let parts = errors.filter { $0.requests > 0 }.sorted { $0.requests > $1.requests }.prefix(limit)
            .map { "\(describe(code: $0.key)) ×\($0.requests)" }
        return "\(total) failed: " + parts.joined(separator: ", ")
    }
}

public enum UsageAggregator {
    /// The day with the most usage, or nil when every day is zero.
    public static func peakDay(_ points: [DailyPoint]) -> DailyPoint? {
        points.filter { $0.value > 0 }.max { $0.value < $1.value }
    }

    private static var utc: Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }

    public static func windows(
        now: Date, dailyTraffic: [TrafficPoint], hourlyTraffic: [TrafficPoint],
        workersDaily: [WorkerUsage], workers24h: [WorkerUsage], r2Ops: [R2OperationUsage]
    ) -> [UsageValue] {
        let today = GQLDate.day(now)
        let sevenDays = GQLDate.day(utc.date(byAdding: .day, value: -6, to: now)!)
        let monthStart = String(today.prefix(7)) + "-01"
        var out: [UsageValue] = []

        func add(_ source: String, _ metric: String, _ window: String, _ value: Double) {
            out.append(UsageValue(source: source, metric: metric, window: window, value: value))
        }
        func inRange(_ date: String, from: String) -> Bool { date >= from && date <= today }

        for (window, start) in [("7d", sevenDays), ("mtd", monthStart)] {
            let pts = dailyTraffic.filter { inRange($0.bucket, from: start) }
            add("http", "requests", window, Double(pts.reduce(0) { $0 + $1.requests }))
            add("http", "errors", window, Double(pts.reduce(0) { $0 + $1.errors }))
            add("http", "bytes", window, Double(pts.reduce(0) { $0 + $1.bytes }))
            let w = workersDaily.filter { inRange($0.date ?? "", from: start) }
            add("workers", "requests", window, Double(w.reduce(0) { $0 + $1.requests }))
            add("workers", "errors", window, Double(w.reduce(0) { $0 + $1.errors }))
            add("workers", "cpu_ms", window, Double(w.reduce(0) { $0 + $1.cpuTimeUs }) / 1000)
        }
        add("http", "requests", "24h", Double(hourlyTraffic.reduce(0) { $0 + $1.requests }))
        add("http", "errors", "24h", Double(hourlyTraffic.reduce(0) { $0 + $1.errors }))
        add("http", "bytes", "24h", Double(hourlyTraffic.reduce(0) { $0 + $1.bytes }))
        add("workers", "requests", "24h", Double(workers24h.reduce(0) { $0 + $1.requests }))
        add("workers", "errors", "24h", Double(workers24h.reduce(0) { $0 + $1.errors }))
        add("workers", "cpu_ms", "24h", Double(workers24h.reduce(0) { $0 + $1.cpuTimeUs }) / 1000)

        var a: Int64 = 0, b: Int64 = 0
        for op in r2Ops {
            switch R2ActionClass.classify(op.action) { case .a: a += op.requests; case .b: b += op.requests; case .free: break }
        }
        add("r2", "ops_class_a", "mtd", Double(a))
        add("r2", "ops_class_b", "mtd", Double(b))
        return out
    }

    /// Workers AI totals since 00:00 UTC (the free allowance resets then), as the `today` window.
    public static func aiWindows(_ stats: AIStats) -> [UsageValue] {
        func sum(_ f: (AIUsage) -> Double) -> Double { stats.models.reduce(0) { $0 + f($1) } }
        func add(_ metric: String, _ value: Double) -> UsageValue { UsageValue(source: "ai", metric: metric, window: "today", value: value) }
        return [add("neurons", sum(\.neurons)), add("requests", sum { Double($0.requests) }),
                add("input_tokens", sum { Double($0.inputTokens) }), add("output_tokens", sum { Double($0.outputTokens) }),
                add("inference_ms", sum { Double($0.inferenceMs) }),
                add("errors", Double(stats.errors.reduce(0) { $0 + $1.requests }))]
    }

    /// One point per day for the last `days` days ending today, with zeros for days without usage.
    public static func aiDailySeries(now: Date, _ daily: [AIDaily], days: Int = 14) -> [DailyPoint] {
        let byDate = Dictionary(daily.map { ($0.date, $0.neurons) }, uniquingKeysWith: +)
        return (0..<days).reversed().map { offset in
            let date = GQLDate.day(utc.date(byAdding: .day, value: -offset, to: now)!)
            return DailyPoint(date: date, source: "ai", metric: "neurons", value: byDate[date] ?? 0)
        }
    }

    /// Per-day totals across zones for sparklines (last `days` days).
    public static func dailySeries(now: Date, dailyTraffic: [TrafficPoint], days: Int = 14) -> [DailyPoint] {
        let start = GQLDate.day(utc.date(byAdding: .day, value: -(days - 1), to: now)!)
        let today = GQLDate.day(now)
        var byDate: [String: (r: Int64, e: Int64, b: Int64)] = [:]
        for p in dailyTraffic where p.bucket >= start && p.bucket <= today {
            let cur = byDate[p.bucket] ?? (0, 0, 0)
            byDate[p.bucket] = (cur.r + p.requests, cur.e + p.errors, cur.b + p.bytes)
        }
        return byDate.keys.sorted().flatMap { d -> [DailyPoint] in
            let v = byDate[d]!
            return [DailyPoint(date: d, source: "http", metric: "requests", value: Double(v.r)),
                    DailyPoint(date: d, source: "http", metric: "errors", value: Double(v.e)),
                    DailyPoint(date: d, source: "http", metric: "bytes", value: Double(v.b))]
        }
    }
}

/// Today's Workers AI usage against the free daily allowance (resets 00:00 UTC).
public struct AIAllowance: Sendable, Equatable {
    public enum Level: Sendable, Equatable { case ok, warning, exceeded }

    public let used: Double
    public let limit: Double
    public let now: Date
    /// True when the stored value was written before today's reset, so it no longer describes today.
    public let isStale: Bool

    public init(used: Double, limit: Double, updatedAt: Date, now: Date) {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        self.isStale = updatedAt < utc.startOfDay(for: now)
        self.used = isStale ? 0 : used
        self.limit = limit
        self.now = now
    }

    public var fraction: Double { limit > 0 ? used / limit : 0 }

    public func level(warnPercent: Double?) -> Level {
        if used >= limit { return .exceeded }
        if let warnPercent, used >= limit * warnPercent / 100 { return .warning }
        return .ok
    }

    public var untilReset: TimeInterval {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let next = utc.date(byAdding: .day, value: 1, to: utc.startOfDay(for: now))!
        return next.timeIntervalSince(now)
    }

    /// Burn rate and end-of-day outlook from the current and previous two hours (never before 00:00 UTC).
    /// nil when there was no recent usage or the stored value predates today's reset.
    public func projection(hourly: [AIHourly]) -> AIProjection? {
        guard !isStale else { return nil }
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let parser = ISO8601DateFormatter()
        let hourStart = utc.dateInterval(of: .hour, for: now)!.start
        let windowStart = max(hourStart.addingTimeInterval(-2 * 3600), utc.startOfDay(for: now))
        let recent = hourly.reduce(0.0) { sum, h in
            guard let t = parser.date(from: h.hour), t >= windowStart, t <= now else { return sum }
            return sum + h.neurons
        }
        guard recent > 0 else { return nil }
        let elapsedHours = max(now.timeIntervalSince(windowStart) / 3600, 0.25)
        let rate = recent / elapsedHours
        let hoursToLimit: Double? = used >= limit ? 0 : (limit - used) / rate
        return AIProjection(neuronsPerHour: rate, projectedAtReset: used + rate * untilReset / 3600,
                            hoursToLimit: hoursToLimit,
                            reachesLimitBeforeReset: (hoursToLimit ?? .infinity) * 3600 < untilReset || used >= limit)
    }

    /// "6h 0m" / "19m" for a duration in hours (at least one minute).
    public static func describe(hours: Double) -> String {
        let minutes = max(Int((hours * 60).rounded()), 1)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    public var resetDescription: String {
        let minutes = Int(untilReset / 60)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}

public struct AIProjection: Sendable, Equatable {
    public let neuronsPerHour: Double
    public let projectedAtReset: Double
    /// Hours until the allowance is used up at the current rate; 0 when it already is.
    public let hoursToLimit: Double?
    public let reachesLimitBeforeReset: Bool
}

/// Editable list prices used for the *estimate* (Cloudflare does not expose month-to-date cost for every account).
public struct PriceTable: Codable, Sendable, Equatable {
    public var r2FreeStorageGB = 10.0
    public var r2PerGBMonth = 0.015
    public var r2ClassAFreeMillions = 1.0
    public var r2ClassAPerMillion = 4.5
    public var r2ClassBFreeMillions = 10.0
    public var r2ClassBPerMillion = 0.36
    public static let `default` = PriceTable()
    public init() {}
}

public struct CostEstimate: Sendable, Equatable {
    public let subscriptions: Double
    public let r2: Double
    public let currency: String
    public var total: Double { subscriptions + r2 }
}

public struct NextInvoice: Sendable, Equatable {
    public let date: Date
    public let amount: Double
}

public enum CostEstimator {
    public static func estimate(
        subscriptions: [Snapshot.SubscriptionRow], r2StorageBytes: Int64, r2ClassAOps: Int64, r2ClassBOps: Int64,
        prices: PriceTable = .default
    ) -> CostEstimate {
        let subs = subscriptions.filter { $0.state.lowercased() == "paid" }.reduce(0.0) { sum, s in
            let months: Double
            switch s.frequency.lowercased() {
            case "yearly", "annually", "annual": months = 12
            case "quarterly": months = 3
            default: months = 1
            }
            return sum + s.price / months
        }
        let storage = max(0, Double(r2StorageBytes) / 1e9 - prices.r2FreeStorageGB) * prices.r2PerGBMonth
        let classA = max(0, Double(r2ClassAOps) / 1e6 - prices.r2ClassAFreeMillions) * prices.r2ClassAPerMillion
        let classB = max(0, Double(r2ClassBOps) / 1e6 - prices.r2ClassBFreeMillions) * prices.r2ClassBPerMillion
        return CostEstimate(subscriptions: subs, r2: storage + classA + classB,
                            currency: subscriptions.first?.currency.uppercased() ?? "USD")
    }

    /// Projects the next invoice only when the last two non-zero invoices form a regular monthly pattern.
    public static func nextInvoice(invoices: [Snapshot.InvoiceRow]) -> NextInvoice? {
        let parser = ISO8601DateFormatter()
        let dated = invoices.filter { $0.amount > 0 }.compactMap { inv in parser.date(from: inv.occurredAt).map { ($0, inv.amount) } }
            .sorted { $0.0 > $1.0 }
        guard dated.count >= 2 else { return nil }
        let (lastDate, lastAmount) = dated[0], (prevDate, prevAmount) = dated[1]
        let gapDays = lastDate.timeIntervalSince(prevDate) / 86_400
        guard (25...35).contains(gapDays), abs(lastAmount - prevAmount) / max(lastAmount, prevAmount) <= 0.25 else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(byAdding: .month, value: 1, to: lastDate).map { NextInvoice(date: $0, amount: lastAmount) }
    }
}

public enum Format {
    private static let en = Locale(identifier: "en_US")

    public static func compact(_ value: Double) -> String {
        let v = abs(value)
        switch v {
        case ..<1_000: return String(Int(value.rounded()))
        case ..<1_000_000: return String(format: "%.1fK", value / 1_000)
        case ..<1_000_000_000: return String(format: "%.1fM", value / 1_000_000)
        default: return String(format: "%.1fB", value / 1_000_000_000)
        }
    }

    /// "llama-3.1-8b-instruct" from "@cf/meta/llama-3.1-8b-instruct".
    public static func modelName(_ id: String) -> String { id.split(separator: "/").last.map(String.init) ?? id }

    public static func bytes(_ value: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .decimal
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: value)
    }

    /// "Nov 8" from a "yyyy-MM-dd" day string, or the input unchanged if it cannot be parsed.
    public static func shortDay(_ day: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX"); parser.timeZone = TimeZone(identifier: "UTC"); parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: day) else { return day }
        let f = DateFormatter()
        f.locale = en; f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "MMM d"
        return f.string(from: date)
    }

    /// "Nov 26" from an ISO-8601 timestamp (UTC), or nil if it cannot be parsed.
    public static func shortDate(_ iso: String?) -> String? {
        guard let iso, let date = ISO8601DateFormatter().date(from: iso) else { return nil }
        let f = DateFormatter()
        f.locale = en; f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "MMM d"
        return f.string(from: date)
    }

    public static func money(_ value: Double, currency: String) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.locale = en
        f.currencyCode = currency.uppercased()
        return f.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }
}
