import Foundation
@testable import CloudflareKit

enum Fx {
    static let now = ISO8601DateFormatter().date(from: "2026-11-08T12:00:00Z")!

    static func run(age: TimeInterval = 60, ok: Bool = true) -> SyncRun {
        let t = now.addingTimeInterval(-age)
        return SyncRun(startedAt: t, finishedAt: t, success: ok, error: ok ? nil : "x")
    }

    static func snapshot(
        tunnels: [Snapshot.TunnelRow] = [], pages: [Snapshot.PageRow] = [],
        requests24h: Double = 1000, errors24h: Double = 0,
        subscriptions: [Snapshot.SubscriptionRow] = [], lastSuccessAge: TimeInterval? = 60,
        aiNeurons: Double? = nil, aiHourly: [AIHourly] = []
    ) -> Snapshot {
        let last = lastSuccessAge.map { run(age: $0) }
        let ai = aiNeurons.map { [UsageValue(source: "ai", metric: "neurons", window: "today", value: $0)] } ?? []
        return Snapshot(
            account: nil, zones: [], workers: [],
            sections: aiNeurons == nil ? [:] : ["workers_ai": .init(ok: true, error: nil, updatedAt: now)], lastRun: last, lastSuccess: last,
            pages: pages, tunnels: tunnels,
            usage: [UsageValue(source: "http", metric: "requests", window: "24h", value: requests24h),
                    UsageValue(source: "http", metric: "errors", window: "24h", value: errors24h)] + ai,
            subscriptions: subscriptions, aiHourly: aiHourly)
    }

    static func tunnel(_ name: String, _ status: String) -> Snapshot.TunnelRow { .init(id: "id-\(name)", name: name, status: status) }

    static func page(_ name: String, _ status: String, at: String = "2026-11-08T10:00:00Z") -> Snapshot.PageRow {
        .init(name: name, subdomain: nil, deploymentStatus: status, deploymentEnvironment: "production", deploymentURL: nil, deploymentAt: at)
    }
}

final class FakeNotifier: Notifier, @unchecked Sendable {
    private let lock = NSLock()
    private var posted: [Alert] = []
    func post(_ alert: Alert) async { lock.withLock { posted.append(alert) } }
    var alerts: [Alert] { lock.lock(); defer { lock.unlock() }; return posted }
}
