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
    public let title: String

    public static func make(snapshot: Snapshot?, now: Date, maxAge: TimeInterval) -> StatusSummary {
        guard let snapshot, snapshot.lastSuccess != nil else { return .init(state: .noData, title: "No data") }
        let title = "\(plural(snapshot.zones.count, "zone")) · \(plural(snapshot.workers.count, "worker"))"
        if Staleness.isStale(lastSuccess: snapshot.lastSuccess?.startedAt, now: now, maxAge: maxAge) {
            return .init(state: .stale, title: title)
        }
        let failedSection = snapshot.sections.values.contains { !$0.ok }
        if snapshot.lastRun?.success == false || failedSection { return .init(state: .warning, title: title) }
        return .init(state: .ok, title: title)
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
