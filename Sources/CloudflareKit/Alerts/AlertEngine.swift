import Foundation
import os

public enum AlertSeverity: Int, Codable, Sendable, Comparable {
    case critical = 0, warning = 1, info = 2
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public struct Alert: Sendable, Equatable {
    public let key: String
    public let title: String
    public let body: String
    public let severity: AlertSeverity
    /// Shown when the condition clears, e.g. `Tunnel "home" recovered`.
    public let resolvedTitle: String

    public init(key: String, title: String, body: String, severity: AlertSeverity, resolvedTitle: String) {
        self.key = key; self.title = title; self.body = body; self.severity = severity; self.resolvedTitle = resolvedTitle
    }
}

public struct ActiveAlert: Codable, Sendable, Equatable {
    public let title: String
    public let resolvedTitle: String
    public let since: Date
}

public struct AlertEvaluation: Sendable, Equatable {
    /// Newly raised problems: notify these.
    public let fresh: [Alert]
    /// Problems that cleared since the last evaluation (empty when recovery notices are off).
    public let recovered: [Alert]
    /// The new persisted state.
    public let active: [String: ActiveAlert]
}

public enum AlertEngine {
    /// Pure and state-based: the caller persists `active`, so restarts never re-notify.
    public static func evaluate(snapshot: Snapshot, settings: AppSettings, active: [String: ActiveAlert], now: Date) -> AlertEvaluation {
        let current = conditions(snapshot: snapshot, settings: settings, now: now)
        let currentKeys = Set(current.map(\.key))

        var newActive: [String: ActiveAlert] = [:]
        for alert in current {
            newActive[alert.key] = active[alert.key]
                ?? ActiveAlert(title: alert.title, resolvedTitle: alert.resolvedTitle, since: now)
        }
        guard settings.alerts.enabled else { return AlertEvaluation(fresh: [], recovered: [], active: newActive) }

        let fresh = current.filter { active[$0.key] == nil }
            .sorted { ($0.severity, $0.key) < ($1.severity, $1.key) }
        let recovered: [Alert] = settings.alerts.notifyOnRecovery
            ? active.filter { !currentKeys.contains($0.key) }.sorted { $0.key < $1.key }.map {
                Alert(key: $0.key, title: $0.value.resolvedTitle, body: "", severity: .info, resolvedTitle: $0.value.resolvedTitle)
            }
            : []
        return AlertEvaluation(fresh: fresh, recovered: recovered, active: newActive)
    }

    /// Every alert condition that is true right now.
    static func conditions(snapshot: Snapshot, settings: AppSettings, now: Date) -> [Alert] {
        let a = settings.alerts
        var out: [Alert] = []

        if a.tunnelDown {
            for t in snapshot.tunnels where t.status == "down" || t.status == "degraded" {
                out.append(Alert(key: "tunnel.\(t.id)", title: "Tunnel \"\(t.name)\" is \(t.status)",
                                 body: "Cloudflare reports the tunnel as \(t.status).",
                                 severity: t.status == "down" ? .critical : .warning,
                                 resolvedTitle: "Tunnel \"\(t.name)\" recovered"))
            }
        }
        if a.pagesFailure {
            for p in snapshot.pages where p.deploymentStatus == "failure" {
                out.append(Alert(key: "pages.\(p.name).\(p.deploymentAt ?? "")", title: "Pages \"\(p.name)\": deployment failed",
                                 body: "The latest \(p.deploymentEnvironment ?? "") deployment failed.", severity: .critical,
                                 resolvedTitle: "Pages \"\(p.name)\" deploys again"))
            }
        }
        if a.errorRate, let requests = snapshot.usage("http", "requests", "24h"), let errors = snapshot.usage("http", "errors", "24h"),
           requests >= Double(a.errorRateMinRequests), requests > 0 {
            let rate = errors / requests * 100
            if rate >= a.errorRatePercent {
                out.append(Alert(key: "http.errorRate", title: String(format: "Error rate %.1f%% in the last 24h", rate),
                                 body: "\(Format.compact(errors)) of \(Format.compact(requests)) requests returned a 5xx.",
                                 severity: .warning, resolvedTitle: "Error rate back to normal"))
            }
        }
        if let limit = a.requestsPer24hLimit, let requests = snapshot.usage("http", "requests", "24h"), requests > Double(limit) {
            out.append(Alert(key: "usage.requests24h", title: "Requests in 24h: \(Format.compact(requests)) (limit \(Format.compact(Double(limit))))",
                             body: "Traffic exceeded your configured 24h request limit.", severity: .warning,
                             resolvedTitle: "Request volume back under the limit"))
        }
        if let limit = a.monthlySpendLimit {
            let estimate = snapshot.costEstimate(prices: settings.prices)
            if estimate.total > limit {
                out.append(Alert(key: "spend.mtd",
                                 title: "Estimated spend \(Format.money(estimate.total, currency: estimate.currency)) exceeds \(Format.money(limit, currency: estimate.currency))",
                                 body: "Month-to-date estimate from list prices; not an invoice.", severity: .warning,
                                 resolvedTitle: "Estimated spend back under the limit"))
            }
        }
        if a.workersAI, let neurons = snapshot.usage("ai", "neurons", "today") {
            let limit = Double(a.workersAIDailyLimit)
            let used = "\(Format.compact(neurons)) of \(Format.compact(limit)) neurons"
            if let percent = a.workersAIWarnPercent, neurons >= limit * percent / 100 {
                out.append(Alert(key: "ai.neurons.warn", title: "Workers AI: \(used) used today",
                                 body: String(format: "%.0f%% of the free daily allowance. It resets at 00:00 UTC.", neurons / limit * 100),
                                 severity: .warning, resolvedTitle: "Workers AI usage reset"))
            }
            // Early warning from the burn rate. Ignored for a short burst early in the day (< 25% used)
            // and once the limit is reached, where the alert below takes over.
            if a.workersAIPaceAlert, neurons < limit, neurons >= limit * 0.25,
               let status = snapshot.sections["workers_ai"],
               let p = AIAllowance(used: neurons, limit: limit, updatedAt: status.updatedAt, now: now).projection(hourly: snapshot.aiHourly),
               p.reachesLimitBeforeReset, let hours = p.hoursToLimit {
                out.append(Alert(key: "ai.neurons.pace", title: "Workers AI on pace to hit its limit in ~\(AIAllowance.describe(hours: hours))",
                                 body: "\(used) used so far, currently \(Format.compact(p.neuronsPerHour)) neurons/h. The allowance resets at 00:00 UTC.",
                                 severity: .warning, resolvedTitle: "Workers AI pace is back under the limit"))
            }
            if neurons >= limit {
                out.append(Alert(key: "ai.neurons.limit", title: "Workers AI daily limit reached (\(used))",
                                 body: "On the Free plan further requests fail until 00:00 UTC; on Paid, usage above the allowance is billed.",
                                 severity: .critical, resolvedTitle: "Workers AI allowance reset"))
            }
        }
        if a.staleData, let last = snapshot.lastSuccess,
           Staleness.isStale(lastSuccess: last.startedAt, now: now, maxAge: TimeInterval(settings.staleAfterMinutes * 60)) {
            out.append(Alert(key: "sync.stale", title: "Cloudflare data is stale",
                             body: "Last successful sync: \(Staleness.ageDescription(since: last.startedAt, now: now)). Check that cfsync is running.",
                             severity: .warning, resolvedTitle: "Cloudflare data is fresh again"))
        }
        return out
    }
}

public protocol Notifier: Sendable {
    func post(_ alert: Alert) async
}

/// `UserDefaults` is documented as thread-safe but is not annotated `Sendable` in the SDK.
public struct AlertStatePersistence: @unchecked Sendable {
    let defaults: UserDefaults
    let key = "alerts.active.v1"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> [String: ActiveAlert] {
        guard let data = defaults.data(forKey: key),
              let state = try? JSONDecoder().decode([String: ActiveAlert].self, from: data) else { return [:] }
        return state
    }

    public func save(_ state: [String: ActiveAlert]) {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: key) }
    }
}

/// Serialises evaluation + persistence so overlapping refreshes can never double-notify.
public actor AlertCoordinator {
    private let notifier: any Notifier
    private let persistence: AlertStatePersistence

    public init(notifier: any Notifier, persistence: AlertStatePersistence = AlertStatePersistence()) {
        self.notifier = notifier
        self.persistence = persistence
    }

    public func process(snapshot: Snapshot?, settings: AppSettings, now: Date = Date()) async {
        // No data (read failure, empty DB) must never look like "everything recovered".
        guard let snapshot, snapshot.lastSuccess != nil else { return }
        let result = AlertEngine.evaluate(snapshot: snapshot, settings: settings, active: persistence.load(), now: now)
        persistence.save(result.active)
        for alert in result.fresh {
            Log.alerts.info("alert raised: \(alert.key, privacy: .public) — \(alert.body, privacy: .private)")
            await notifier.post(alert)
        }
        for alert in result.recovered {
            Log.alerts.info("alert cleared: \(alert.key, privacy: .public)")
            await notifier.post(alert)
        }
    }
}
