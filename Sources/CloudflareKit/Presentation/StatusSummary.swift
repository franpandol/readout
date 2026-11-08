import Foundation

public enum HealthState: String, CaseIterable, Sendable {
    case ok, warning, stale, noData

    /// SF Symbol shown in the menu bar.
    public var symbolName: String {
        switch self {
        case .ok: return "cloud.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .stale: return "clock.badge.exclamationmark"
        case .noData: return "cloud"
        }
    }
}

public struct StatusSummary: Sendable, Equatable {
    public let state: HealthState
    /// Text shown next to the menu bar icon (depends on the chosen format).
    public let title: String
    /// Always "N zones · M workers"; used inside the popover.
    public let headline: String
    /// Human-readable problems worth the user's attention (down tunnel, failed deployment).
    public let issues: [String]

    public init(state: HealthState, title: String, headline: String? = nil, issues: [String] = []) {
        self.state = state; self.title = title; self.headline = headline ?? title; self.issues = issues
    }

    public static func make(
        snapshot: Snapshot?, now: Date, maxAge: TimeInterval,
        titleFormat: TitleFormat = .counts, prices: PriceTable = .default
    ) -> StatusSummary {
        guard let snapshot, snapshot.lastSuccess != nil else { return .init(state: .noData, title: "No data") }
        let issues = attention(snapshot)
        let counts = "\(plural(snapshot.zones.count, "zone")) · \(plural(snapshot.workers.count, "worker"))"
        let estimate = snapshot.costEstimate(prices: prices)
        let cost = Format.money(estimate.total, currency: estimate.currency)
        let title: String
        switch titleFormat {
        case .counts: title = counts
        case .cost: title = cost
        case .countsAndCost: title = "\(counts) · \(cost)"
        case .iconOnly: title = ""
        }
        if Staleness.isStale(lastSuccess: snapshot.lastSuccess?.startedAt, now: now, maxAge: maxAge) {
            return .init(state: .stale, title: title, headline: counts, issues: issues)
        }
        let failedSection = snapshot.sections.values.contains { !$0.ok }
        if snapshot.lastRun?.success == false || failedSection || !issues.isEmpty {
            return .init(state: .warning, title: title, headline: counts, issues: issues)
        }
        return .init(state: .ok, title: title, headline: counts)
    }

    static func attention(_ s: Snapshot) -> [String] {
        var out: [String] = []
        for t in s.tunnels where t.status == "down" || t.status == "degraded" {
            out.append("Tunnel \"\(t.name)\" is \(t.status)")
        }
        for p in s.pages where p.deploymentStatus == "failure" {
            out.append("Pages \"\(p.name)\": latest deployment failed")
        }
        return out
    }

    private static func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
}

extension Staleness {
    public static func ageDescription(since date: Date?, now: Date) -> String {
        guard let date else { return "never" }
        let s = max(0, now.timeIntervalSince(date))
        switch s {
        case ..<60: return "just now"
        case ..<3_600: return "\(Int(s / 60)) min ago"
        case ..<86_400: return "\(Int(s / 3_600)) h ago"
        default: return "\(Int(s / 86_400)) d ago"
        }
    }
}
