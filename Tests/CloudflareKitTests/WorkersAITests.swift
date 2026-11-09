import Testing
import Foundation
@testable import CloudflareKit

@Suite struct WorkersAITests {
    static let now = ISO8601DateFormatter().date(from: "2026-11-08T12:00:00Z")!

    private func makeDB() throws -> SQLiteDatabase {
        let db = try SQLiteDatabase(path: ":memory:"); try Migrator.migrate(db); return db
    }

    private static func route(_ req: URLRequest, failAI: Bool = false, counter: Recorder<String>? = nil) -> StubResponse {
        Phase3SyncTests.extraRoute(req, failAI: failAI, counter: counter) ?? Phase2SyncTests.route(req)
    }

    // MARK: aggregation

    static let sample = AIStats(
        models: [AIUsage(model: "a", neurons: 6500.5, requests: 40, inputTokens: 120_000, outputTokens: 30_000, inferenceMs: 40_000),
                 AIUsage(model: "b", neurons: 999.5, requests: 10, inputTokens: 5_000, outputTokens: 0, inferenceMs: 1_000)],
        sources: [], tags: [], errors: [AIBreakdown(key: "3040", neurons: 0, requests: 2)], hourly: [], daily: [])

    @Test func aggregatorSumsTodaysTotals() {
        let v = UsageAggregator.aiWindows(Self.sample)
        func val(_ m: String) -> Double? { v.first { $0.metric == m }?.value }
        #expect(val("neurons") == 7500 && val("requests") == 50)
        #expect(val("input_tokens") == 125_000 && val("output_tokens") == 30_000)
        #expect(val("inference_ms") == 41_000 && val("errors") == 2)
        #expect(v.allSatisfy { $0.source == "ai" && $0.window == "today" })
    }

    @Test func aggregatorReturnsZerosWhenNoUsage() {
        let v = UsageAggregator.aiWindows(AIStats.empty)
        #expect(v.first { $0.metric == "neurons" }?.value == 0)
    }

    @Test func dailySeriesFillsMissingDaysWithZero() {
        let stats = AIStats(models: [], sources: [], tags: [], errors: [], hourly: [],
                            daily: [AIDaily(date: "2026-11-08", neurons: 17_610), AIDaily(date: "2026-11-01", neurons: 11), AIDaily(date: "2026-10-01", neurons: 5)])
        let series = UsageAggregator.aiDailySeries(now: Self.now, stats.daily, days: 14)
        #expect(series.count == 14 && series.first?.date == "2026-10-26" && series.last?.date == "2026-11-08")
        #expect(series.first { $0.date == "2026-11-08" }?.value == 17_610)
        #expect(series.first { $0.date == "2026-11-05" }?.value == 0)
        #expect(!series.contains { $0.date == "2026-10-01" }, "outside the window")
        #expect(series.allSatisfy { $0.source == "ai" && $0.metric == "neurons" })
    }

    @Test func modelNamesDropTheNamespace() {
        #expect(Format.modelName("@cf/meta/llama-3.1-8b-instruct") == "llama-3.1-8b-instruct")
        #expect(Format.modelName("plain") == "plain")
    }

    @Test func averageLatencyIsInferenceTimeOverRequests() {
        #expect(AIUsage(model: "m", neurons: 1, requests: 40, inferenceMs: 40_000).avgInferenceMs == 1_000)
        #expect(AIUsage(model: "m", neurons: 1, requests: 0).avgInferenceMs == nil)
    }

    // MARK: API

    @Test func statsQueryIsReadOnlyAndCoversTheWindows() async throws {
        let bodies = Recorder<String>()
        let client = makeStubbedClient { req in
            bodies.add(String(data: req.httpBody ?? Data(), encoding: .utf8) ?? "")
            return Self.route(req)
        }
        let midnight = ISO8601DateFormatter().date(from: "2026-11-08T00:00:00Z")!
        let since = ISO8601DateFormatter().date(from: "2026-10-26T00:00:00Z")!
        let stats = try await client.workersAIStats(accountID: "acc1", since: since, from: midnight, to: Self.now)

        #expect(stats.models.count == 2 && stats.models.map(\.neurons).reduce(0, +) == 7500)
        let llama = try #require(stats.models.first { $0.model.contains("llama") })
        #expect(llama.inputTokens == 120_000 && llama.outputTokens == 30_000 && llama.inferenceMs == 40_000 && llama.requests == 40)
        #expect(stats.sources.map(\.key).sorted() == ["binding", "rest"])
        #expect(stats.tags.contains { $0.key == "blog" && $0.neurons == 1500 })
        #expect(stats.errors == [AIBreakdown(key: "3040", neurons: 0, requests: 2)])
        #expect(stats.hourly.count == 2 && stats.daily.count == 2)

        let body = try #require(bodies.all.first { $0.contains("aiInferenceAdaptiveGroups") })
        #expect(body.contains("2026-11-08T00:00:00Z") && body.contains("2026-10-26T00:00:00Z"))
        #expect(body.contains("errorCode_gt") && !body.lowercased().contains("mutation"))
        #expect(bodies.all.filter { $0.contains("aiInferenceAdaptiveGroups") }.count == 1, "one request for all breakdowns")
    }

    @Test func missingOptionalDimensionsDecodeSafely() async throws {
        let client = makeStubbedClient { req in
            if String(data: req.httpBody ?? Data(), encoding: .utf8)?.contains("aiInferenceAdaptiveGroups") == true {
                return Phase3SyncTests.gql(#"{"viewer":{"accounts":[{"models":[{"dimensions":{"modelId":null},"sum":{"totalNeurons":null},"count":null}],"sources":[{"dimensions":{"requestSource":null},"sum":{"totalNeurons":3},"count":1}],"tags":[],"errors":[],"hourly":[],"daily":[]}]}}"#)
            }
            return Self.route(req)
        }
        let stats = try await client.workersAIStats(accountID: "acc1", since: Self.now, from: Self.now, to: Self.now)
        #expect(stats.models == [AIUsage(model: "unknown", neurons: 0, requests: 0)])
        #expect(stats.sources.first?.key == "unknown")
    }

    // MARK: sync

    @Test func syncStoresTodaysNeurons() async throws {
        let db = try makeDB()
        let client = makeStubbedClient { Self.route($0) }
        let summary = await SyncService(client: client, db: db, now: { Self.now }).run(accountID: "acc1")
        #expect(summary.success, "\(summary.failures)")
        let snap = try SnapshotReader(db: db).read()
        #expect(snap.usage("ai", "neurons", "today") == 7500)
        #expect(snap.usage("ai", "requests", "today") == 50)
        #expect(snap.sections["workers_ai"]?.ok == true)
    }

    @Test func syncStoresBreakdownsHistoryAndTotals() async throws {
        let db = try makeDB()
        let client = makeStubbedClient { Self.route($0) }
        let summary = await SyncService(client: client, db: db, now: { Self.now }).run(accountID: "acc1")
        #expect(summary.success, "\(summary.failures)")
        let snap = try SnapshotReader(db: db).read()

        #expect(snap.usage("ai", "input_tokens", "today") == 125_000 && snap.usage("ai", "errors", "today") == 2)
        #expect(snap.aiModels.map(\.model) == ["@cf/meta/llama-3.1-8b-instruct", "@cf/baai/bge-base-en-v1.5"], "sorted by neurons")
        #expect(snap.aiModels.first?.inferenceMs == 40_000)
        #expect(snap.aiSources.map(\.key) == ["binding", "rest"])
        #expect(snap.aiTags.map(\.key) == ["", "blog"] || snap.aiTags.map(\.key) == ["blog", ""])
        #expect(snap.aiErrors.first?.key == "3040" && snap.aiErrors.first?.requests == 2)
        #expect(snap.aiHourly.map(\.neurons) == [5000, 2500])
        let history = snap.dailySeries.filter { $0.source == "ai" }
        #expect(history.count == 14 && history.last?.value == 7500)
    }

    @Test func emptyResultClearsPreviousBreakdowns() async throws {
        let db = try makeDB()
        _ = await SyncService(client: makeStubbedClient { Self.route($0) }, db: db, now: { Self.now }).run(accountID: "acc1")
        let quiet = makeStubbedClient { req in
            if String(data: req.httpBody ?? Data(), encoding: .utf8)?.contains("aiInferenceAdaptiveGroups") == true {
                return Phase3SyncTests.gql(#"{"viewer":{"accounts":[{"models":[],"sources":[],"tags":[],"errors":[],"hourly":[],"daily":[]}]}}"#)
            }
            return Self.route(req)
        }
        _ = await SyncService(client: quiet, db: db, now: { Self.now }).run(accountID: "acc1", force: true)
        let snap = try SnapshotReader(db: db).read()
        #expect(snap.aiModels.isEmpty && snap.aiSources.isEmpty && snap.aiErrors.isEmpty && snap.aiHourly.isEmpty)
        #expect(snap.usage("ai", "neurons", "today") == 0)
    }

    @Test func syncIsThrottledUntilForced() async throws {
        let db = try makeDB()
        let calls = Recorder<String>()
        let clock = Recorder<Date>()
        clock.add(Self.now)
        let client = makeStubbedClient { req in
            if String(data: req.httpBody ?? Data(), encoding: .utf8)?.contains("aiInferenceAdaptiveGroups") == true { calls.add("ai") }
            return Self.route(req)
        }
        let service = SyncService(client: client, db: db, now: { clock.all.last! })

        _ = await service.run(accountID: "acc1")
        #expect(calls.all.count == 1)

        clock.add(Self.now.addingTimeInterval(60))        // within the 5-minute interval
        _ = await service.run(accountID: "acc1")
        #expect(calls.all.count == 1)

        clock.add(Self.now.addingTimeInterval(6 * 60))    // past the interval
        _ = await service.run(accountID: "acc1")
        #expect(calls.all.count == 2)

        _ = await service.run(accountID: "acc1", force: true)
        #expect(calls.all.count == 3)
    }

    @Test func aiFailureIsIsolatedAndKeepsPreviousRows() async throws {
        let db = try makeDB()
        let okClient = makeStubbedClient { Self.route($0) }
        _ = await SyncService(client: okClient, db: db, now: { Self.now }).run(accountID: "acc1")

        let badClient = makeStubbedClient { Self.route($0, failAI: true) }
        let summary = await SyncService(client: badClient, db: db, now: { Self.now }).run(accountID: "acc1", force: true)
        #expect(Set(summary.failures.keys) == ["workers_ai"])
        let snap = try SnapshotReader(db: db).read()
        #expect(snap.usage("ai", "neurons", "today") == 7500)   // previous value retained
        #expect(snap.sections["workers_ai"]?.ok == false)
        #expect(snap.sections["traffic"]?.ok == true)
    }
}

@Suite struct AIAllowanceTests {
    static let now = ISO8601DateFormatter().date(from: "2026-11-08T19:30:00Z")!

    @Test func fractionIsUsedOverLimitAndCanExceedOne() {
        #expect(AIAllowance(used: 2_500, limit: 10_000, updatedAt: Self.now, now: Self.now).fraction == 0.25)
        #expect(AIAllowance(used: 12_000, limit: 10_000, updatedAt: Self.now, now: Self.now).fraction == 1.2)
    }

    @Test func resetCountdownTargetsNextMidnightUTC() {
        let a = AIAllowance(used: 0, limit: 10_000, updatedAt: Self.now, now: Self.now)
        #expect(a.untilReset == 4.5 * 3600)
        #expect(a.resetDescription == "4h 30m")
        let soon = AIAllowance(used: 0, limit: 10_000, updatedAt: Self.now, now: ISO8601DateFormatter().date(from: "2026-11-08T23:41:00Z")!)
        #expect(soon.resetDescription == "19m")
    }

    @Test func valueFromBeforeTodaysResetIsTreatedAsZero() {
        let yesterday = ISO8601DateFormatter().date(from: "2026-11-07T23:58:00Z")!
        let a = AIAllowance(used: 9_900, limit: 10_000, updatedAt: yesterday, now: Self.now)
        #expect(a.used == 0 && a.isStale)
        #expect(!AIAllowance(used: 9_900, limit: 10_000, updatedAt: Self.now, now: Self.now).isStale)
    }

    @Test func levelMatchesAlertThresholds() {
        func level(_ used: Double) -> AIAllowance.Level {
            AIAllowance(used: used, limit: 10_000, updatedAt: Self.now, now: Self.now).level(warnPercent: 80)
        }
        #expect(level(7_999) == .ok && level(8_000) == .warning && level(10_000) == .exceeded)
        #expect(AIAllowance(used: 8_000, limit: 10_000, updatedAt: Self.now, now: Self.now).level(warnPercent: nil) == .ok)
    }
}

@Suite struct AIProjectionTests {
    static func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
    static func allowance(used: Double, now: Date, limit: Double = 10_000) -> AIAllowance {
        AIAllowance(used: used, limit: limit, updatedAt: now, now: now)
    }
    static func hour(_ iso: String, _ n: Double) -> AIHourly { AIHourly(hour: iso, neurons: n) }

    @Test func ratesFromTheCurrentAndPreviousTwoHours() throws {
        let now = Self.at("2026-11-08T19:30:00Z")
        let hourly = [Self.hour("2026-11-08T10:00:00Z", 99_999),      // too old, ignored
                      Self.hour("2026-11-08T17:00:00Z", 300), Self.hour("2026-11-08T18:00:00Z", 600), Self.hour("2026-11-08T19:00:00Z", 300)]
        let p = try #require(Self.allowance(used: 3_000, now: now).projection(hourly: hourly))
        #expect(p.neuronsPerHour == 480)                               // 1200 over 2.5 h
        #expect(p.projectedAtReset == 3_000 + 480 * 4.5)
        #expect(!p.reachesLimitBeforeReset && p.hoursToLimit != nil)
    }

    @Test func flagsWhenTheLimitWillBeHitBeforeReset() throws {
        let now = Self.at("2026-11-08T19:30:00Z")
        let hourly = [Self.hour("2026-11-08T17:00:00Z", 300), Self.hour("2026-11-08T18:00:00Z", 600), Self.hour("2026-11-08T19:00:00Z", 300)]
        let p = try #require(Self.allowance(used: 9_000, now: now).projection(hourly: hourly))
        #expect(p.reachesLimitBeforeReset)
        #expect(abs((p.hoursToLimit ?? 0) - 1000.0 / 480) < 0.001)
    }

    @Test func alreadyOverTheLimitReportsZeroHours() throws {
        let now = Self.at("2026-11-08T19:30:00Z")
        let p = try #require(Self.allowance(used: 12_000, now: now).projection(hourly: [Self.hour("2026-11-08T19:00:00Z", 500)]))
        #expect(p.reachesLimitBeforeReset && p.hoursToLimit == 0)
    }

    @Test func windowNeverReachesBackBeforeMidnightUTC() throws {
        let now = Self.at("2026-11-08T00:30:00Z")
        let p = try #require(Self.allowance(used: 100, now: now).projection(hourly: [Self.hour("2026-11-08T00:00:00Z", 100)]))
        #expect(p.neuronsPerHour == 200)                               // 100 over 0.5 h, not 2.5 h
    }

    @Test func noRecentUsageOrStaleDataGivesNoProjection() {
        let now = Self.at("2026-11-08T19:30:00Z")
        #expect(Self.allowance(used: 3_000, now: now).projection(hourly: [Self.hour("2026-11-08T10:00:00Z", 3_000)]) == nil)
        #expect(Self.allowance(used: 0, now: now).projection(hourly: []) == nil)
        let stale = AIAllowance(used: 5_000, limit: 10_000, updatedAt: Self.at("2026-11-07T23:00:00Z"), now: now)
        #expect(stale.projection(hourly: [Self.hour("2026-11-08T19:00:00Z", 500)]) == nil)
    }
}

@Suite struct AISchemaTests {
    @Test func migrationCreatesAITables() throws {
        let db = try SQLiteDatabase(path: ":memory:"); try Migrator.migrate(db)
        for t in ["ai_models", "ai_breakdown", "ai_hourly"] {
            #expect(try db.query("SELECT name FROM sqlite_master WHERE type='table' AND name=?", [.text(t)]).count == 1, "\(t)")
        }
    }
}

@Suite struct AIPresentationTests {
    @Test func knownErrorCodeIsExplained() {
        #expect(AIErrorText.describe(code: "4006") == "daily allowance used up")
    }

    @Test func unknownErrorCodeFallsBackToCode() {
        #expect(AIErrorText.describe(code: "5018") == "error 5018")
    }

    @Test func failureSummaryListsCountsMostCommonFirst() {
        let errs = [AIBreakdown(key: "5018", neurons: 0, requests: 1), AIBreakdown(key: "4006", neurons: 0, requests: 19)]
        #expect(AIErrorText.summary(errs) == "20 failed: daily allowance used up ×19, error 5018 ×1")
    }

    @Test func noFailuresGivesNoSummary() {
        #expect(AIErrorText.summary([]) == nil)
    }

    @Test func peakDayPicksHighestAndFormatsDate() {
        let pts = [DailyPoint(date: "2026-11-07", source: "ai", metric: "neurons", value: 5),
                   DailyPoint(date: "2026-11-08", source: "ai", metric: "neurons", value: 17_610),
                   DailyPoint(date: "2026-11-09", source: "ai", metric: "neurons", value: 0)]
        let peak = UsageAggregator.peakDay(pts)
        #expect(peak?.date == "2026-11-08")
        #expect(peak?.value == 17_610)
        #expect(Format.shortDay("2026-11-08") == "Nov 8")
    }

    @Test func peakDayIsNilWhenAllZero() {
        #expect(UsageAggregator.peakDay([DailyPoint(date: "2026-11-09", source: "ai", metric: "neurons", value: 0)]) == nil)
    }
}
