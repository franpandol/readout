import Testing
import Foundation
@testable import CloudflareKit

@Suite struct SettingsTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "test-\(UUID().uuidString)")! }

    @Test func defaultsAreSensible() {
        let s = AppSettings()
        #expect(s.refreshSeconds == 5 && s.staleAfterMinutes == 15)
        #expect(s.alerts.enabled && s.alerts.tunnelDown && s.alerts.pagesFailure)
        #expect(s.alerts.requestsPer24hLimit == nil && s.alerts.monthlySpendLimit == 10)
        #expect(Set(DashboardSection.allCases).isSubset(of: s.visibleSections))
        #expect(s.titleFormat == .counts)
    }

    @Test func migrationCopiesOnlyMissingKeys() {
        let d = defaults()
        d.set(Data("keep".utf8), forKey: "settings.v1")
        PreferencesMigration.copyMissingKeys(
            from: ["settings.v1": Data("old".utf8), "alerts.active.v1": Data("alerts".utf8)],
            into: d)
        #expect(d.data(forKey: "settings.v1") == Data("keep".utf8))
        #expect(d.data(forKey: "alerts.active.v1") == Data("alerts".utf8))
    }

    @Test func roundTripsThroughUserDefaults() {
        let p = SettingsPersistence(defaults: defaults())
        var s = AppSettings()
        s.refreshSeconds = 30; s.titleFormat = .cost; s.alerts.errorRatePercent = 9
        s.visibleSections.remove(.billing); s.prices.r2PerGBMonth = 0.02
        p.save(s)
        #expect(p.load() == s)
    }

    @Test func missingOrCorruptDataFallsBackToDefaults() {
        #expect(SettingsPersistence(defaults: defaults()).load() == AppSettings())
        let d = defaults(); d.set(Data("garbage".utf8), forKey: "settings.v1")
        #expect(SettingsPersistence(defaults: d).load() == AppSettings())
    }

    @Test func olderSavedSettingsWithMissingKeysStillLoad() throws {
        let d = defaults()
        d.set(Data(#"{"refreshSeconds":60}"#.utf8), forKey: "settings.v1")
        let s = SettingsPersistence(defaults: d).load()
        #expect(s.refreshSeconds == 60)
        #expect(s.alerts.enabled && s.staleAfterMinutes == 15, "new fields take defaults")
    }

    @Test func workersAIDefaultsAreTenThousandNeuronsWarningAtEightyPercent() {
        let a = AppSettings().alerts
        #expect(a.workersAI && a.workersAIDailyLimit == 10_000 && a.workersAIWarnPercent == 80 && a.workersAIPaceAlert)
    }

    @Test func workersAIAlertValuesAreClamped() {
        var s = AppSettings()
        s.alerts.workersAIDailyLimit = 0; s.alerts.workersAIWarnPercent = 500
        var n = s.normalized()
        #expect(n.alerts.workersAIDailyLimit == 1 && n.alerts.workersAIWarnPercent == 100)
        s.alerts.workersAIWarnPercent = -5
        n = s.normalized()
        #expect(n.alerts.workersAIWarnPercent == nil, "non-positive means off")
    }

    @Test func workersAISectionAppearsForUsersWhoSavedSettingsBeforeItExisted() throws {
        let old = #"{"visibleSections":["zones","workers","pages"],"alerts":{}}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        #expect(s.shows(.workersAI), "newly added section is shown once")
        #expect(s.shows(.zones) && !s.shows(.billing), "other choices are preserved")
    }

    @Test func hidingWorkersAIStaysHiddenAfterReload() {
        let p = SettingsPersistence(defaults: defaults())
        var s = AppSettings(); s.visibleSections.remove(.workersAI)
        p.save(s)
        #expect(!p.load().shows(.workersAI))
    }

    @Test func disabledPaceAlertStaysDisabledAfterReload() {
        let p = SettingsPersistence(defaults: defaults())
        var s = AppSettings(); s.alerts.workersAIPaceAlert = false
        p.save(s)
        #expect(p.load().alerts.workersAIPaceAlert == false)
        let old = try? JSONDecoder().decode(AppSettings.self, from: Data(#"{"alerts":{"workersAI":true}}"#.utf8))
        #expect(old?.alerts.workersAIPaceAlert == true, "absent key takes the default")
    }

    @Test func disabledWarningStaysDisabledAfterReload() {
        let p = SettingsPersistence(defaults: defaults())
        var s = AppSettings(); s.alerts.workersAIWarnPercent = nil
        p.save(s)
        #expect(p.load().alerts.workersAIWarnPercent == nil)
    }

    @Test func valuesAreClampedToSafeRanges() {
        var s = AppSettings()
        s.refreshSeconds = 0; s.staleAfterMinutes = 1; s.alerts.errorRatePercent = 500
        s.alerts.monthlySpendLimit = -3; s.alerts.requestsPer24hLimit = 0
        let n = s.normalized()
        #expect(n.refreshSeconds == 2 && n.staleAfterMinutes == 5 && n.alerts.errorRatePercent == 100)
        #expect(n.alerts.monthlySpendLimit == nil && n.alerts.requestsPer24hLimit == nil)
        s.refreshSeconds = 99_999
        #expect(s.normalized().refreshSeconds == 300)
    }

    @Test func savingNormalizesInput() {
        let p = SettingsPersistence(defaults: defaults())
        var s = AppSettings(); s.refreshSeconds = 1
        p.save(s)
        #expect(p.load().refreshSeconds == 2)
    }

    @Test func titleFormatsControlMenuBarTextButNotTheHeadline() {
        let run = Fx.run()
        let snap = Snapshot(account: nil, zones: [.init(id: "z", name: "z.com", status: "active", paused: false, plan: nil)],
                            workers: [], sections: [:], lastRun: run, lastSuccess: run)
        func t(_ f: TitleFormat) -> StatusSummary { StatusSummary.make(snapshot: snap, now: Fx.now, maxAge: 900, titleFormat: f) }
        #expect(t(.counts).title == "1 zone · 0 workers")
        #expect(t(.cost).title == "$0.00")
        #expect(t(.countsAndCost).title == "1 zone · 0 workers · $0.00")
        #expect(t(.iconOnly).title == "")
        #expect(t(.iconOnly).headline == "1 zone · 0 workers")
    }

    @Test func sectionVisibilityHelper() {
        var s = AppSettings()
        #expect(s.shows(.tunnels))
        s.visibleSections.remove(.tunnels)
        #expect(!s.shows(.tunnels))
    }
}

@Suite struct SettingsNullabilityTests {
    /// A limit the user switched OFF (nil) must stay off after reload, not snap back to its default.
    @Test func disabledSpendLimitStaysDisabledAfterReload() {
        let p = SettingsPersistence(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!)
        var s = AppSettings(); s.alerts.monthlySpendLimit = nil
        p.save(s)
        #expect(p.load().alerts.monthlySpendLimit == nil)
    }
}
