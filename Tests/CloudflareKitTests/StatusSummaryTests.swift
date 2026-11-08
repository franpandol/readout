import Testing
import Foundation
@testable import CloudflareKit

@Suite struct StatusSummaryTests {
    let now = Date(timeIntervalSince1970: 100_000)

    private func snapshot(
        zones: Int = 5, workers: Int = 0, lastSuccessAge: TimeInterval? = 60,
        lastRunOK: Bool = true, sectionFailure: Bool = false
    ) -> Snapshot {
        let run = lastSuccessAge.map {
            SyncRun(startedAt: now.addingTimeInterval(-$0), finishedAt: now.addingTimeInterval(-$0), success: true, error: nil)
        }
        let latest = lastRunOK ? run : SyncRun(startedAt: now.addingTimeInterval(-30), finishedAt: now, success: false, error: "x")
        return Snapshot(
            account: .init(id: "a", name: "Acme", type: "standard"),
            zones: (0..<zones).map { .init(id: "z\($0)", name: "z\($0).com", status: "active", paused: false, plan: nil) },
            workers: (0..<workers).map { .init(name: "w\($0)", modifiedOn: nil) },
            sections: sectionFailure ? ["workers": .init(ok: false, error: "boom", updatedAt: now)] : [:],
            lastRun: latest, lastSuccess: run)
    }

    @Test func nilOrNeverSyncedMeansNoData() {
        #expect(StatusSummary.make(snapshot: nil, now: now, maxAge: 900).state == .noData)
        #expect(StatusSummary.make(snapshot: snapshot(lastSuccessAge: nil), now: now, maxAge: 900).state == .noData)
    }

    @Test func healthyTitleCountsZonesAndWorkers() {
        let s = StatusSummary.make(snapshot: snapshot(zones: 5, workers: 12), now: now, maxAge: 900)
        #expect(s.state == .ok)
        #expect(s.title == "5 zones · 12 workers")
    }

    @Test func singularLabels() {
        let s = StatusSummary.make(snapshot: snapshot(zones: 1, workers: 1), now: now, maxAge: 900)
        #expect(s.title == "1 zone · 1 worker")
    }

    @Test func staleWhenLastSuccessTooOld() {
        let s = StatusSummary.make(snapshot: snapshot(lastSuccessAge: 901), now: now, maxAge: 900)
        #expect(s.state == .stale)
    }

    @Test func warningWhenLatestRunFailedButDataFresh() {
        let s = StatusSummary.make(snapshot: snapshot(lastRunOK: false), now: now, maxAge: 900)
        #expect(s.state == .warning)
    }

    @Test func warningWhenASectionFailed() {
        #expect(StatusSummary.make(snapshot: snapshot(sectionFailure: true), now: now, maxAge: 900).state == .warning)
    }

    @Test func eachStateHasADistinctSymbol() {
        let names = Set(HealthState.allCases.map(\.symbolName))
        #expect(names.count == HealthState.allCases.count)
    }

    @Test func ageDescriptions() {
        func d(_ s: TimeInterval) -> String { Staleness.ageDescription(since: now.addingTimeInterval(-s), now: now) }
        #expect(d(5) == "just now")
        #expect(d(90) == "1 min ago")
        #expect(d(300) == "5 min ago")
        #expect(d(7_200) == "2 h ago")
        #expect(d(200_000) == "2 d ago")
        #expect(Staleness.ageDescription(since: nil, now: now) == "never")
    }
}
