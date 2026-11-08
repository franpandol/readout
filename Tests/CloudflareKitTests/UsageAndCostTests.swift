import Testing
import Foundation
@testable import CloudflareKit

@Suite struct UsageAndCostTests {
    static let now = ISO8601DateFormatter().date(from: "2026-11-08T12:00:00Z")!

    static func pt(_ date: String, _ r: Int64, _ e: Int64, _ b: Int64, zone: String = "z1") -> TrafficPoint {
        TrafficPoint(zoneTag: zone, bucket: date, requests: r, bytes: b, errors: e)
    }

    private func value(_ v: [UsageValue], _ source: String, _ metric: String, _ window: String) -> Double? {
        v.first { $0.source == source && $0.metric == metric && $0.window == window }?.value
    }

    @Test func windowsSplitSevenDayAndMonthToDateAtUTCBoundaries() {
        let daily = [
            Self.pt("2026-11-08", 100, 5, 2000), Self.pt("2026-11-08", 20, 0, 400, zone: "z2"),   // two zones, same day
            Self.pt("2026-11-02", 50, 1, 1000),    // exactly 6 days before: inside 7d
            Self.pt("2026-11-01", 10, 0, 100),     // outside 7d, inside MTD
            Self.pt("2026-10-31", 999, 9, 9999),   // last month: excluded from both
        ]
        let v = UsageAggregator.windows(now: Self.now, dailyTraffic: daily, hourlyTraffic: [], workersDaily: [], workers24h: [], r2Ops: [])
        #expect(value(v, "http", "requests", "7d") == 170)
        #expect(value(v, "http", "requests", "mtd") == 180)
        #expect(value(v, "http", "errors", "7d") == 6)
        #expect(value(v, "http", "bytes", "mtd") == 3500)
    }

    @Test func twentyFourHourWindowSumsHourlyBuckets() {
        let hourly = [Self.pt("2026-11-08T10:00:00Z", 30, 3, 600), Self.pt("2026-11-08T09:00:00Z", 10, 0, 100)]
        let v = UsageAggregator.windows(now: Self.now, dailyTraffic: [], hourlyTraffic: hourly, workersDaily: [], workers24h: [], r2Ops: [])
        #expect(value(v, "http", "requests", "24h") == 40)
        #expect(value(v, "http", "errors", "24h") == 3)
    }

    @Test func emptyInputsStillEmitZeroedWindows() {
        let v = UsageAggregator.windows(now: Self.now, dailyTraffic: [], hourlyTraffic: [], workersDaily: [], workers24h: [], r2Ops: [])
        #expect(value(v, "http", "requests", "7d") == 0)
        #expect(value(v, "workers", "cpu_ms", "mtd") == 0)
        #expect(value(v, "r2", "ops_class_a", "mtd") == 0)
    }

    @Test func workersConvertCPUMicrosecondsToMilliseconds() {
        let w = [WorkerUsage(date: "2026-11-07", script: "a", requests: 10, errors: 1, cpuTimeUs: 2_500),
                 WorkerUsage(date: "2026-11-06", script: "b", requests: 5, errors: 0, cpuTimeUs: 500)]
        let v = UsageAggregator.windows(now: Self.now, dailyTraffic: [], hourlyTraffic: [], workersDaily: w, workers24h: [], r2Ops: [])
        #expect(value(v, "workers", "requests", "7d") == 15)
        #expect(value(v, "workers", "cpu_ms", "7d") == 3)
    }

    @Test func r2OperationsAreSplitIntoBillingClasses() {
        let ops = [R2OperationUsage(action: "PutObject", requests: 100), R2OperationUsage(action: "ListObjects", requests: 20),
                   R2OperationUsage(action: "GetObject", requests: 1000), R2OperationUsage(action: "HeadObject", requests: 5),
                   R2OperationUsage(action: "DeleteObject", requests: 777)]
        let v = UsageAggregator.windows(now: Self.now, dailyTraffic: [], hourlyTraffic: [], workersDaily: [], workers24h: [], r2Ops: ops)
        #expect(value(v, "r2", "ops_class_a", "mtd") == 120)
        #expect(value(v, "r2", "ops_class_b", "mtd") == 1005)
        #expect(R2ActionClass.classify("DeleteObject") == .free)
        #expect(R2ActionClass.classify("SomethingNew") == .a, "unknown actions are priced conservatively as Class A")
    }

    @Test func dailySeriesSumsZonesAndKeepsLastFourteenDays() {
        var pts = (1...20).map { Self.pt(String(format: "2026-10-%02d", $0 + 10 > 31 ? 31 : $0 + 10), 1, 0, 1) }
        pts += [Self.pt("2026-11-08", 5, 1, 10), Self.pt("2026-11-08", 7, 0, 20, zone: "z2")]
        let series = UsageAggregator.dailySeries(now: Self.now, dailyTraffic: pts, days: 14)
        #expect(series.filter { $0.metric == "requests" && $0.date == "2026-11-08" }.first?.value == 12)
        #expect(Set(series.map(\.date)).count <= 14)
        #expect(!series.contains { $0.date < "2026-10-26" })
    }

    // MARK: cost

    private func sub(_ price: Double, _ freq: String, state: String = "Paid") -> Snapshot.SubscriptionRow {
        .init(id: UUID().uuidString, name: "p", price: price, currency: "USD", frequency: freq, state: state, periodEnd: nil)
    }

    @Test func r2OverageIsCostedBeyondFreeTier() {
        let est = CostEstimator.estimate(subscriptions: [], r2StorageBytes: 20_000_000_000, r2ClassAOps: 3_000_000, r2ClassBOps: 20_000_000)
        #expect(abs(est.r2 - 12.75) < 0.0001)   // 0.15 storage + 9.00 class A + 3.60 class B
        #expect(est.subscriptions == 0)
    }

    @Test func withinFreeTierCostsNothing() {
        let est = CostEstimator.estimate(subscriptions: [], r2StorageBytes: 115_000_000, r2ClassAOps: 5_000, r2ClassBOps: 200_000)
        #expect(est.total == 0)
    }

    @Test func subscriptionsAreNormalisedToMonthlyAndIgnoreInactive() {
        let est = CostEstimator.estimate(subscriptions: [sub(5, "monthly"), sub(120, "yearly"), sub(50, "monthly", state: "Cancelled")],
                                         r2StorageBytes: 0, r2ClassAOps: 0, r2ClassBOps: 0)
        #expect(est.subscriptions == 15)
    }

    private func inv(_ date: String, _ amount: Double) -> Snapshot.InvoiceRow {
        .init(id: date, occurredAt: date, amount: amount, currency: "USD", status: "CLOSED")
    }

    @Test func nextInvoiceProjectedOnlyForRegularMonthlyPattern() throws {
        let regular = [inv("2026-10-26T10:00:00Z", 10.46), inv("2026-09-26T10:00:00Z", 10.44)]
        let next = try #require(CostEstimator.nextInvoice(invoices: regular))
        #expect(abs(next.amount - 10.46) < 0.001)
        #expect(ISO8601DateFormatter().string(from: next.date).hasPrefix("2026-11-26"))
        #expect(CostEstimator.nextInvoice(invoices: [inv("2026-10-26T10:00:00Z", 10.46)]) == nil, "one invoice is not a pattern")
        #expect(CostEstimator.nextInvoice(invoices: [inv("2026-10-26T10:00:00Z", 10), inv("2026-09-26T10:00:00Z", 50)]) == nil, "irregular amounts")
        #expect(CostEstimator.nextInvoice(invoices: [inv("2026-10-26T10:00:00Z", 10), inv("2026-06-26T10:00:00Z", 10)]) == nil, "irregular cadence")
        #expect(CostEstimator.nextInvoice(invoices: []) == nil)
    }

    @Test func zeroValueInvoicesAreIgnoredForProjection() {
        let zeros = [inv("2026-10-26T10:00:00Z", 0), inv("2026-09-26T10:00:00Z", 0)]
        #expect(CostEstimator.nextInvoice(invoices: zeros) == nil)
    }
}

@Suite struct FormatTests {
    @Test func compactCounts() {
        #expect(Format.compact(0) == "0")
        #expect(Format.compact(999) == "999")
        #expect(Format.compact(1_234) == "1.2K")
        #expect(Format.compact(3_400_000) == "3.4M")
        #expect(Format.compact(2_000_000_000) == "2.0B")
    }
    @Test func bytes() {
        #expect(Format.bytes(0) == "0 bytes")
        #expect(Format.bytes(115_573_357).hasSuffix("MB"))
    }
    @Test func money() {
        #expect(Format.money(10.456, currency: "usd") == "$10.46")
        #expect(Format.money(0, currency: "USD") == "$0.00")
    }
}

@Suite struct SnapshotDerivedTests {
    private func snap(buckets: [String], storage: [String]) -> Snapshot {
        Snapshot(account: nil, zones: [], workers: [], sections: [:], lastRun: nil, lastSuccess: nil,
                 r2Buckets: buckets.map { .init(name: $0, createdAt: nil) },
                 r2Storage: storage.map { .init(bucket: $0, payloadBytes: 1, metadataBytes: 0, objectCount: 1) })
    }

    /// Found live: the bucket list omits non-default jurisdictions (e.g. EU) that storage analytics includes.
    @Test func bucketCountIncludesJurisdictionBucketsOnlySeenInAnalytics() {
        #expect(snap(buckets: ["a", "b"], storage: ["a", "b", "eu"]).r2BucketCount == 3)
        #expect(snap(buckets: ["a"], storage: []).r2BucketCount == 1)
        #expect(snap(buckets: [], storage: []).r2BucketCount == 0)
    }

    @Test func shortDateFormatsISOStrings() {
        #expect(Format.shortDate("2026-11-26T00:00:00Z") == "Nov 26")
        #expect(Format.shortDate("garbage") == nil)
        #expect(Format.shortDate(nil) == nil)
    }
}
