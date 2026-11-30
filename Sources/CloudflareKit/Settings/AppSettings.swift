import Foundation

public enum DashboardSection: String, Codable, CaseIterable, Sendable {
    case zones, workers, workersAI, pages, tunnels, traffic, storage, billing
    public var title: String {
        switch self {
        case .zones: "Zones"
        case .workers: "Workers"
        case .workersAI: "Workers AI"
        case .pages: "Pages"
        case .tunnels: "Tunnels"
        case .traffic: "Traffic"
        case .storage: "Storage (R2, D1, KV)"
        case .billing: "Billing"
        }
    }
}

public enum TitleFormat: String, Codable, CaseIterable, Sendable {
    case counts, cost, countsAndCost, iconOnly
    public var label: String {
        switch self {
        case .counts: "Zones · Workers"
        case .cost: "Estimated cost"
        case .countsAndCost: "Zones · Workers · Cost"
        case .iconOnly: "Icon only"
        }
    }
}

public struct AlertSettings: Codable, Sendable, Equatable {
    public var enabled = true
    public var tunnelDown = true
    public var pagesFailure = true
    public var errorRate = true
    public var errorRatePercent = 5.0
    public var errorRateMinRequests = 200
    /// nil = off.
    public var requestsPer24hLimit: Int? = nil
    /// nil = off.
    public var monthlySpendLimit: Double? = 10
    public var staleData = true
    public var notifyOnRecovery = true
    /// Workers AI free allowance: neurons per day (resets 00:00 UTC) and the master toggle for its alerts.
    public var workersAI = true
    public var workersAIDailyLimit = 10_000
    /// Warn at this percentage of the daily limit. nil = off (the alert at 100% stays on).
    public var workersAIWarnPercent: Double? = 80
    /// Warn early when the current pace will use the whole allowance before the reset.
    public var workersAIPaceAlert = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case enabled, tunnelDown, pagesFailure, errorRate, errorRatePercent, errorRateMinRequests
        case requestsPer24hLimit, monthlySpendLimit, staleData, notifyOnRecovery
        case workersAI, workersAIDailyLimit, workersAIWarnPercent, workersAIPaceAlert
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AlertSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        tunnelDown = try c.decodeIfPresent(Bool.self, forKey: .tunnelDown) ?? d.tunnelDown
        pagesFailure = try c.decodeIfPresent(Bool.self, forKey: .pagesFailure) ?? d.pagesFailure
        errorRate = try c.decodeIfPresent(Bool.self, forKey: .errorRate) ?? d.errorRate
        errorRatePercent = try c.decodeIfPresent(Double.self, forKey: .errorRatePercent) ?? d.errorRatePercent
        errorRateMinRequests = try c.decodeIfPresent(Int.self, forKey: .errorRateMinRequests) ?? d.errorRateMinRequests
        // A stored null means "off"; an absent key means "use the default".
        requestsPer24hLimit = c.contains(.requestsPer24hLimit) ? try c.decodeIfPresent(Int.self, forKey: .requestsPer24hLimit) : d.requestsPer24hLimit
        monthlySpendLimit = c.contains(.monthlySpendLimit) ? try c.decodeIfPresent(Double.self, forKey: .monthlySpendLimit) : d.monthlySpendLimit
        staleData = try c.decodeIfPresent(Bool.self, forKey: .staleData) ?? d.staleData
        notifyOnRecovery = try c.decodeIfPresent(Bool.self, forKey: .notifyOnRecovery) ?? d.notifyOnRecovery
        workersAI = try c.decodeIfPresent(Bool.self, forKey: .workersAI) ?? d.workersAI
        workersAIDailyLimit = try c.decodeIfPresent(Int.self, forKey: .workersAIDailyLimit) ?? d.workersAIDailyLimit
        workersAIPaceAlert = try c.decodeIfPresent(Bool.self, forKey: .workersAIPaceAlert) ?? d.workersAIPaceAlert
        workersAIWarnPercent = c.contains(.workersAIWarnPercent) ? try c.decodeIfPresent(Double.self, forKey: .workersAIWarnPercent) : d.workersAIWarnPercent
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(tunnelDown, forKey: .tunnelDown)
        try c.encode(pagesFailure, forKey: .pagesFailure)
        try c.encode(errorRate, forKey: .errorRate)
        try c.encode(errorRatePercent, forKey: .errorRatePercent)
        try c.encode(errorRateMinRequests, forKey: .errorRateMinRequests)
        try c.encode(requestsPer24hLimit, forKey: .requestsPer24hLimit)   // writes null when off
        try c.encode(monthlySpendLimit, forKey: .monthlySpendLimit)
        try c.encode(staleData, forKey: .staleData)
        try c.encode(notifyOnRecovery, forKey: .notifyOnRecovery)
        try c.encode(workersAI, forKey: .workersAI)
        try c.encode(workersAIDailyLimit, forKey: .workersAIDailyLimit)
        try c.encode(workersAIWarnPercent, forKey: .workersAIWarnPercent)   // writes null when off
        try c.encode(workersAIPaceAlert, forKey: .workersAIPaceAlert)
    }
}

public struct AppSettings: Codable, Sendable, Equatable {
    /// How often the app re-checks the local database file (the launchd agent controls how often data changes).
    public var refreshSeconds = 5
    public var staleAfterMinutes = 15
    public var titleFormat = TitleFormat.counts
    public var visibleSections = Set(DashboardSection.allCases)
    public var alerts = AlertSettings()
    public var prices = PriceTable.default
    /// Bumped when a new `DashboardSection` is added, so it can be shown once to users with saved settings.
    var sectionsVersion = AppSettings.currentSectionsVersion
    static let currentSectionsVersion = 1

    public init() {}

    enum CodingKeys: String, CodingKey { case refreshSeconds, staleAfterMinutes, titleFormat, visibleSections, alerts, prices, sectionsVersion }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        refreshSeconds = try c.decodeIfPresent(Int.self, forKey: .refreshSeconds) ?? d.refreshSeconds
        staleAfterMinutes = try c.decodeIfPresent(Int.self, forKey: .staleAfterMinutes) ?? d.staleAfterMinutes
        titleFormat = try c.decodeIfPresent(TitleFormat.self, forKey: .titleFormat) ?? d.titleFormat
        visibleSections = try c.decodeIfPresent(Set<DashboardSection>.self, forKey: .visibleSections) ?? d.visibleSections
        alerts = try c.decodeIfPresent(AlertSettings.self, forKey: .alerts) ?? d.alerts
        prices = try c.decodeIfPresent(PriceTable.self, forKey: .prices) ?? d.prices
        // Settings saved before version 1 predate the Workers AI section: show it once, keep their other choices.
        let saved = try c.decodeIfPresent(Int.self, forKey: .sectionsVersion) ?? 0
        if saved < 1 { visibleSections.insert(.workersAI) }
        sectionsVersion = Self.currentSectionsVersion
    }

    public func shows(_ section: DashboardSection) -> Bool { visibleSections.contains(section) }

    public func normalized() -> AppSettings {
        var s = self
        s.refreshSeconds = min(max(refreshSeconds, 2), 300)
        s.staleAfterMinutes = min(max(staleAfterMinutes, 5), 1440)
        s.alerts.errorRatePercent = min(max(alerts.errorRatePercent, 0.1), 100)
        s.alerts.errorRateMinRequests = min(max(alerts.errorRateMinRequests, 0), 10_000_000)
        s.alerts.requestsPer24hLimit = alerts.requestsPer24hLimit.flatMap { $0 > 0 ? $0 : nil }
        s.alerts.monthlySpendLimit = alerts.monthlySpendLimit.flatMap { $0 > 0 ? $0 : nil }
        s.alerts.workersAIDailyLimit = min(max(alerts.workersAIDailyLimit, 1), 100_000_000)
        s.alerts.workersAIWarnPercent = alerts.workersAIWarnPercent.flatMap { $0 > 0 ? min($0, 100) : nil }
        s.prices.r2FreeStorageGB = max(0, prices.r2FreeStorageGB)
        s.prices.r2PerGBMonth = max(0, prices.r2PerGBMonth)
        s.prices.r2ClassAFreeMillions = max(0, prices.r2ClassAFreeMillions)
        s.prices.r2ClassAPerMillion = max(0, prices.r2ClassAPerMillion)
        s.prices.r2ClassBFreeMillions = max(0, prices.r2ClassBFreeMillions)
        s.prices.r2ClassBPerMillion = max(0, prices.r2ClassBPerMillion)
        return s
    }
}

/// `UserDefaults` is documented as thread-safe but is not annotated `Sendable` in the SDK.
public struct SettingsPersistence: @unchecked Sendable {
    let defaults: UserDefaults
    let key = "settings.v1"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> AppSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return settings.normalized()
    }

    public func save(_ settings: AppSettings) {
        if let data = try? JSONEncoder().encode(settings.normalized()) { defaults.set(data, forKey: key) }
    }
}

/// Copies settings and alert state from the previous bundle id the first time Readout launches.
public enum PreferencesMigration {
    public static let legacyBundleID = "com.fpandol.cloudflare-status-bar"
    public static let keys = ["settings.v1", "alerts.active.v1"]

    public static func copyMissingKeys(from legacy: [String: Any], into defaults: UserDefaults) {
        for key in keys where defaults.object(forKey: key) == nil {
            if let value = legacy[key] { defaults.set(value, forKey: key) }
        }
    }

    public static func migrateIntoStandardDefaults() {
        guard let legacy = UserDefaults.standard.persistentDomain(forName: legacyBundleID) else { return }
        copyMissingKeys(from: legacy, into: .standard)
    }
}
