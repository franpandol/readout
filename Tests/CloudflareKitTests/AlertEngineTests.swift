import Testing
import Foundation
@testable import CloudflareKit

@Suite struct AlertEngineTests {
    let settings = AppSettings()

    private func eval(_ snap: Snapshot, settings: AppSettings? = nil, active: [String: ActiveAlert] = [:]) -> AlertEvaluation {
        AlertEngine.evaluate(snapshot: snap, settings: settings ?? self.settings, active: active, now: Fx.now)
    }

    @Test func downTunnelRaisesCriticalAlertOnce() {
        let snap = Fx.snapshot(tunnels: [Fx.tunnel("home", "down"), Fx.tunnel("ok", "healthy"), Fx.tunnel("idle", "inactive")])
        let first = eval(snap)
        #expect(first.fresh.count == 1)
        #expect(first.fresh[0].severity == .critical)
        #expect(first.fresh[0].title.contains("home") && first.fresh[0].title.contains("down"))
        let second = eval(snap, active: first.active)
        #expect(second.fresh.isEmpty, "no repeat while the condition persists")
        #expect(second.recovered.isEmpty)
    }

    @Test func degradedTunnelIsAWarning() {
        let e = eval(Fx.snapshot(tunnels: [Fx.tunnel("lab", "degraded")]))
        #expect(e.fresh.first?.severity == .warning)
    }

    @Test func recoveryIsReportedOnceWhenConditionClears() {
        let down = eval(Fx.snapshot(tunnels: [Fx.tunnel("home", "down")]))
        let up = eval(Fx.snapshot(tunnels: [Fx.tunnel("home", "healthy")]), active: down.active)
        #expect(up.recovered.count == 1)
        #expect(up.recovered[0].severity == .info)
        #expect(up.recovered[0].title.contains("home"))
        #expect(up.active.isEmpty)
        #expect(eval(Fx.snapshot(tunnels: [Fx.tunnel("home", "healthy")]), active: up.active).recovered.isEmpty)
    }

    @Test func recoveryNotificationsCanBeDisabled() {
        var s = settings; s.alerts.notifyOnRecovery = false
        let down = eval(Fx.snapshot(tunnels: [Fx.tunnel("home", "down")]), settings: s)
        let up = eval(Fx.snapshot(tunnels: [Fx.tunnel("home", "healthy")]), settings: s, active: down.active)
        #expect(up.recovered.isEmpty && up.active.isEmpty)
    }

    @Test func failedPagesDeploymentAlertsPerDeployment() {
        let failed = eval(Fx.snapshot(pages: [Fx.page("site", "failure")]))
        #expect(failed.fresh.count == 1 && failed.fresh[0].title.contains("site"))
        let samePersisting = eval(Fx.snapshot(pages: [Fx.page("site", "failure")]), active: failed.active)
        #expect(samePersisting.fresh.isEmpty)
        // fixed, then a *new* failure later -> alerts again
        let fixed = eval(Fx.snapshot(pages: [Fx.page("site", "success", at: "2026-11-08T11:00:00Z")]), active: failed.active)
        #expect(fixed.recovered.count == 1)
        let again = eval(Fx.snapshot(pages: [Fx.page("site", "failure", at: "2026-11-08T11:30:00Z")]), active: fixed.active)
        #expect(again.fresh.count == 1)
    }

    @Test func errorRateNeedsBothThresholdAndMinimumTraffic() {
        #expect(eval(Fx.snapshot(requests24h: 1000, errors24h: 60)).fresh.contains { $0.key == "http.errorRate" })   // 6%
        #expect(!eval(Fx.snapshot(requests24h: 1000, errors24h: 40)).fresh.contains { $0.key == "http.errorRate" })  // 4%
        #expect(eval(Fx.snapshot(requests24h: 50, errors24h: 50)).fresh.isEmpty, "below minimum request volume")
        let e = eval(Fx.snapshot(requests24h: 1000, errors24h: 72)).fresh.first { $0.key == "http.errorRate" }
        #expect(e?.title.contains("7.2%") == true)
    }

    @Test func requestUsageLimitOnlyWhenConfigured() {
        #expect(eval(Fx.snapshot(requests24h: 5_000_000)).fresh.isEmpty, "off by default")
        var s = settings; s.alerts.requestsPer24hLimit = 1_000_000
        #expect(eval(Fx.snapshot(requests24h: 5_000_000), settings: s).fresh.contains { $0.key == "usage.requests24h" })
        #expect(eval(Fx.snapshot(requests24h: 900_000), settings: s).fresh.isEmpty)
    }

    @Test func workersAIWarnsAtThresholdAndIsCriticalAtTheLimit() {
        #expect(eval(Fx.snapshot(aiNeurons: 7_999)).fresh.isEmpty, "below the 80% default")
        #expect(eval(Fx.snapshot()).fresh.isEmpty, "no AI data, no alert")

        let warn = eval(Fx.snapshot(aiNeurons: 8_000)).fresh
        #expect(warn.map(\.key) == ["ai.neurons.warn"])
        #expect(warn.first?.severity == .warning)
        #expect(warn.first?.title.contains("8.0K") == true && warn.first?.title.contains("10.0K") == true)

        let full = eval(Fx.snapshot(aiNeurons: 10_000)).fresh
        #expect(Set(full.map(\.key)) == ["ai.neurons.warn", "ai.neurons.limit"])
        #expect(full.first { $0.key == "ai.neurons.limit" }?.severity == .critical)
    }

    @Test func workersAIAlertEscalatesWithoutSpuriousRecovery() {
        let warn = eval(Fx.snapshot(aiNeurons: 8_500))
        let full = eval(Fx.snapshot(aiNeurons: 10_500), active: warn.active)
        #expect(full.fresh.map(\.key) == ["ai.neurons.limit"])
        #expect(full.recovered.isEmpty)
        let reset = eval(Fx.snapshot(aiNeurons: 0), active: full.active)
        #expect(Set(reset.recovered.map(\.key)) == ["ai.neurons.warn", "ai.neurons.limit"])
    }

    @Test func workersAIThresholdAndLimitAreConfigurable() {
        var s = settings
        s.alerts.workersAIDailyLimit = 1_000
        s.alerts.workersAIWarnPercent = 50
        #expect(eval(Fx.snapshot(aiNeurons: 500), settings: s).fresh.map(\.key) == ["ai.neurons.warn"])
        s.alerts.workersAIWarnPercent = nil     // warning off, hard-limit alert stays
        #expect(eval(Fx.snapshot(aiNeurons: 500), settings: s).fresh.isEmpty)
        #expect(eval(Fx.snapshot(aiNeurons: 1_000), settings: s).fresh.map(\.key) == ["ai.neurons.limit"])
        s.alerts.workersAI = false              // master toggle silences both
        #expect(eval(Fx.snapshot(aiNeurons: 5_000), settings: s).fresh.isEmpty)
    }

    /// 1,000 neurons/h over the last two hours; at 12:00 UTC there are 12 h to the reset.
    static let steady = [AIHourly(hour: "2026-11-08T10:00:00Z", neurons: 1_000), AIHourly(hour: "2026-11-08T11:00:00Z", neurons: 1_000)]

    @Test func paceAlertFiresWhenTheLimitWillBeHitBeforeReset() {
        let e = eval(Fx.snapshot(aiNeurons: 4_000, aiHourly: Self.steady))        // (10,000 - 4,000) / 1,000/h = 6 h < 12 h
        let pace = e.fresh.first { $0.key == "ai.neurons.pace" }
        #expect(pace?.severity == .warning)
        #expect(pace?.title.contains("6h") == true)
        #expect(e.fresh.count == 1, "below the 80% warning, so the pace alert is the only one")
    }

    @Test func paceAlertStaysQuietWhenThePaceIsSlowOrUsageIsLow() {
        let slow = [AIHourly(hour: "2026-11-08T10:00:00Z", neurons: 100), AIHourly(hour: "2026-11-08T11:00:00Z", neurons: 100)]
        #expect(eval(Fx.snapshot(aiNeurons: 4_000, aiHourly: slow)).fresh.isEmpty, "100/h will not reach the limit")
        #expect(eval(Fx.snapshot(aiNeurons: 2_000, aiHourly: Self.steady)).fresh.isEmpty, "a short burst early in the day is ignored below 25%")
        #expect(eval(Fx.snapshot(aiNeurons: 4_000)).fresh.isEmpty, "no hourly data, no projection")
    }

    @Test func paceAlertIsReplacedByTheLimitAlertOnceReached() {
        let keys = Set(eval(Fx.snapshot(aiNeurons: 10_500, aiHourly: Self.steady)).fresh.map(\.key))
        #expect(keys == ["ai.neurons.warn", "ai.neurons.limit"])
    }

    @Test func paceAlertCanBeSwitchedOffIndependently() {
        var s = settings
        s.alerts.workersAIPaceAlert = false
        #expect(eval(Fx.snapshot(aiNeurons: 4_000, aiHourly: Self.steady), settings: s).fresh.isEmpty)
        s.alerts.workersAIPaceAlert = true; s.alerts.workersAI = false
        #expect(eval(Fx.snapshot(aiNeurons: 4_000, aiHourly: Self.steady), settings: s).fresh.isEmpty, "master toggle wins")
    }

    @Test func spendLimitUsesTheEstimate() {
        let sub = Snapshot.SubscriptionRow(id: "s", name: "Workers Paid", price: 20, currency: "USD", frequency: "monthly", state: "Paid", periodEnd: nil)
        let over = eval(Fx.snapshot(subscriptions: [sub]))                     // default limit $10
        #expect(over.fresh.contains { $0.key == "spend.mtd" && $0.title.contains("$20.00") })
        var s = settings; s.alerts.monthlySpendLimit = nil
        #expect(eval(Fx.snapshot(subscriptions: [sub]), settings: s).fresh.isEmpty)
    }

    @Test func staleDataAlertsButNeverSyncedDoesNot() {
        #expect(eval(Fx.snapshot(lastSuccessAge: 3 * 3600)).fresh.contains { $0.key == "sync.stale" })
        #expect(eval(Fx.snapshot(lastSuccessAge: 60)).fresh.isEmpty)
        #expect(eval(Fx.snapshot(lastSuccessAge: nil)).fresh.isEmpty)
    }

    @Test func perRuleTogglesAreRespected() {
        var s = settings
        s.alerts.tunnelDown = false; s.alerts.pagesFailure = false; s.alerts.staleData = false
        let snap = Fx.snapshot(tunnels: [Fx.tunnel("a", "down")], pages: [Fx.page("p", "failure")], lastSuccessAge: 10 * 3600)
        #expect(eval(snap, settings: s).fresh.isEmpty)
    }

    @Test func disabledAlertsStaySilentButTrackStateSoReenablingDoesNotSpam() {
        var off = settings; off.alerts.enabled = false
        let snap = Fx.snapshot(tunnels: [Fx.tunnel("a", "down")])
        let silent = eval(snap, settings: off)
        #expect(silent.fresh.isEmpty && silent.recovered.isEmpty)
        #expect(silent.active.keys.contains("tunnel.id-a"))
        #expect(eval(snap, active: silent.active).fresh.isEmpty)
    }

    @Test func freshAlertsAreSortedBySeverityThenKey() {
        let e = eval(Fx.snapshot(tunnels: [Fx.tunnel("z", "degraded"), Fx.tunnel("a", "down")]))
        #expect(e.fresh.map(\.severity) == [.critical, .warning])
    }
}
