import Foundation

private struct StatusCount: Decodable, Sendable { let edgeResponseStatus: Int; let requests: Int64 }
private struct TrafficSum: Decodable, Sendable {
    let requests: Int64
    let bytes: Int64
    let responseStatusMap: [StatusCount]?
    var serverErrors: Int64 { (responseStatusMap ?? []).filter { $0.edgeResponseStatus >= 500 }.reduce(0) { $0 + $1.requests } }
}
private struct Viewer<T: Decodable & Sendable>: Decodable, Sendable { let viewer: T }
private struct DailyZones: Decodable, Sendable {
    struct Zone: Decodable, Sendable {
        struct Group: Decodable, Sendable { struct Dim: Decodable, Sendable { let date: String }; let dimensions: Dim; let sum: TrafficSum }
        let zoneTag: String
        let httpRequests1dGroups: [Group]
    }
    let zones: [Zone]
}
private struct HourlyZones: Decodable, Sendable {
    struct Zone: Decodable, Sendable {
        struct Group: Decodable, Sendable { struct Dim: Decodable, Sendable { let datetime: String }; let dimensions: Dim; let sum: TrafficSum }
        let zoneTag: String
        let httpRequests1hGroups: [Group]
    }
    let zones: [Zone]
}

extension CloudflareClient {
    /// GraphQL zone queries are limited to 10 zones each.
    private static func chunks(_ ids: [String]) -> [[String]] {
        stride(from: 0, to: ids.count, by: 10).map { Array(ids[$0..<min($0 + 10, ids.count)]) }
    }

    public func zoneTrafficDaily(zoneIDs: [String], since: Date) async throws -> [TrafficPoint] {
        let query = """
        query($zs:[String!]!,$since:Date!){viewer{zones(filter:{zoneTag_in:$zs}){zoneTag \
        httpRequests1dGroups(limit:10000,filter:{date_geq:$since}){dimensions{date} \
        sum{requests bytes responseStatusMap{edgeResponseStatus requests}}}}}}
        """
        var out: [TrafficPoint] = []
        for chunk in Self.chunks(zoneIDs) {
            let r: Viewer<DailyZones> = try await graphql(query, variables: ["zs": .strings(chunk), "since": .string(GQLDate.day(since))])
            for z in r.viewer.zones {
                for g in z.httpRequests1dGroups {
                    out.append(TrafficPoint(zoneTag: z.zoneTag, bucket: g.dimensions.date, requests: g.sum.requests,
                                            bytes: g.sum.bytes, errors: g.sum.serverErrors))
                }
            }
        }
        return out
    }

    public func zoneTrafficHourly(zoneIDs: [String], from: Date, to: Date) async throws -> [TrafficPoint] {
        let query = """
        query($zs:[String!]!,$from:Time!,$to:Time!){viewer{zones(filter:{zoneTag_in:$zs}){zoneTag \
        httpRequests1hGroups(limit:10000,filter:{datetime_geq:$from,datetime_leq:$to}){dimensions{datetime} \
        sum{requests bytes responseStatusMap{edgeResponseStatus requests}}}}}}
        """
        var out: [TrafficPoint] = []
        for chunk in Self.chunks(zoneIDs) {
            let r: Viewer<HourlyZones> = try await graphql(query, variables: [
                "zs": .strings(chunk), "from": .string(GQLDate.time(from)), "to": .string(GQLDate.time(to))])
            for z in r.viewer.zones {
                for g in z.httpRequests1hGroups {
                    out.append(TrafficPoint(zoneTag: z.zoneTag, bucket: g.dimensions.datetime, requests: g.sum.requests,
                                            bytes: g.sum.bytes, errors: g.sum.serverErrors))
                }
            }
        }
        return out
    }

    // MARK: Workers

    private struct WorkerAccounts: Decodable, Sendable {
        struct Account: Decodable, Sendable {
            struct Group: Decodable, Sendable {
                struct Dim: Decodable, Sendable { let date: String?; let scriptName: String }
                struct Sum: Decodable, Sendable { let requests: Int64; let errors: Int64; let cpuTimeUs: Int64? }
                let dimensions: Dim
                let sum: Sum
            }
            let workersInvocationsAdaptive: [Group]
        }
        let accounts: [Account]
    }

    private func workerRows(_ r: Viewer<WorkerAccounts>) -> [WorkerUsage] {
        (r.viewer.accounts.first?.workersInvocationsAdaptive ?? []).map {
            WorkerUsage(date: $0.dimensions.date, script: $0.dimensions.scriptName, requests: $0.sum.requests,
                        errors: $0.sum.errors, cpuTimeUs: $0.sum.cpuTimeUs ?? 0)
        }
    }

    public func workersDaily(accountID: String, since: Date, until: Date = Date()) async throws -> [WorkerUsage] {
        let query = """
        query($t:String!,$since:Date!,$until:Date!){viewer{accounts(filter:{accountTag:$t}){\
        workersInvocationsAdaptive(limit:10000,filter:{date_geq:$since,date_leq:$until}){dimensions{date scriptName} \
        sum{requests errors cpuTimeUs}}}}}
        """
        let r: Viewer<WorkerAccounts> = try await graphql(query, variables: [
            "t": .string(accountID), "since": .string(GQLDate.day(since)), "until": .string(GQLDate.day(until))])
        return workerRows(r)
    }

    public func workersTotals(accountID: String, from: Date, to: Date) async throws -> [WorkerUsage] {
        let query = """
        query($t:String!,$from:Time!,$to:Time!){viewer{accounts(filter:{accountTag:$t}){\
        workersInvocationsAdaptive(limit:10000,filter:{datetime_geq:$from,datetime_leq:$to}){dimensions{scriptName} \
        sum{requests errors cpuTimeUs}}}}}
        """
        let r: Viewer<WorkerAccounts> = try await graphql(query, variables: [
            "t": .string(accountID), "from": .string(GQLDate.time(from)), "to": .string(GQLDate.time(to))])
        return workerRows(r)
    }

    // MARK: R2

    private struct R2StorageAccounts: Decodable, Sendable {
        struct Account: Decodable, Sendable {
            struct Group: Decodable, Sendable {
                struct Dim: Decodable, Sendable { let bucketName: String }
                struct Max: Decodable, Sendable { let payloadSize: Int64; let metadataSize: Int64; let objectCount: Int64 }
                let dimensions: Dim
                let max: Max
            }
            let r2StorageAdaptiveGroups: [Group]
        }
        let accounts: [Account]
    }

    private struct R2OpsAccounts: Decodable, Sendable {
        struct Account: Decodable, Sendable {
            struct Group: Decodable, Sendable {
                struct Dim: Decodable, Sendable { let actionType: String }
                struct Sum: Decodable, Sendable { let requests: Int64 }
                let dimensions: Dim
                let sum: Sum
            }
            let r2OperationsAdaptiveGroups: [Group]
        }
        let accounts: [Account]
    }

    public func r2Storage(accountID: String, from: Date, to: Date) async throws -> [R2StorageUsage] {
        let query = """
        query($t:String!,$from:Time!,$to:Time!){viewer{accounts(filter:{accountTag:$t}){\
        r2StorageAdaptiveGroups(limit:1000,filter:{datetime_geq:$from,datetime_leq:$to}){dimensions{bucketName} \
        max{payloadSize metadataSize objectCount}}}}}
        """
        let r: Viewer<R2StorageAccounts> = try await graphql(query, variables: [
            "t": .string(accountID), "from": .string(GQLDate.time(from)), "to": .string(GQLDate.time(to))])
        return (r.viewer.accounts.first?.r2StorageAdaptiveGroups ?? []).map {
            R2StorageUsage(bucket: $0.dimensions.bucketName, payloadBytes: $0.max.payloadSize,
                           metadataBytes: $0.max.metadataSize, objectCount: $0.max.objectCount)
        }
    }

    public func r2Operations(accountID: String, from: Date, to: Date) async throws -> [R2OperationUsage] {
        let query = """
        query($t:String!,$from:Time!,$to:Time!){viewer{accounts(filter:{accountTag:$t}){\
        r2OperationsAdaptiveGroups(limit:1000,filter:{datetime_geq:$from,datetime_leq:$to}){dimensions{actionType} \
        sum{requests}}}}}
        """
        let r: Viewer<R2OpsAccounts> = try await graphql(query, variables: [
            "t": .string(accountID), "from": .string(GQLDate.time(from)), "to": .string(GQLDate.time(to))])
        return (r.viewer.accounts.first?.r2OperationsAdaptiveGroups ?? []).map {
            R2OperationUsage(action: $0.dimensions.actionType, requests: $0.sum.requests)
        }
    }

    // MARK: Workers AI

    private struct AIAccounts: Decodable, Sendable {
        struct Account: Decodable, Sendable {
            struct Group<D: Decodable & Sendable, S: Decodable & Sendable>: Decodable, Sendable {
                let dimensions: D
                let sum: S?
                let count: Int64?
            }
            struct Model: Decodable, Sendable { let modelId: String? }
            struct Source: Decodable, Sendable { let requestSource: String? }
            struct Tag: Decodable, Sendable { let tag: String? }
            struct ErrorDim: Decodable, Sendable { let errorCode: Int64? }
            struct Hour: Decodable, Sendable { let datetimeHour: String }
            struct Day: Decodable, Sendable { let date: String }
            struct Neurons: Decodable, Sendable { let totalNeurons: Double? }
            struct Totals: Decodable, Sendable {
                let totalNeurons: Double?
                let totalInputTokens: Double?
                let totalOutputTokens: Double?
                let totalInferenceTimeMs: Double?
            }
            let models: [Group<Model, Totals>]
            let sources: [Group<Source, Neurons>]
            let tags: [Group<Tag, Neurons>]
            let errors: [Group<ErrorDim, Neurons>]
            let hourly: [Group<Hour, Neurons>]
            let daily: [Group<Day, Neurons>]
        }
        let accounts: [Account]
    }

    /// Workers AI usage in a single request: per model, request source, tag and error code since `from`
    /// (00:00 UTC today), hourly buckets for the burn rate, and daily neuron totals since `since`.
    public func workersAIStats(accountID: String, since: Date, from: Date, to: Date) async throws -> AIStats {
        let window = "filter:{datetime_geq:$from,datetime_leq:$to}"
        let query = """
        query($t:String!,$since:Time!,$from:Time!,$to:Time!){viewer{accounts(filter:{accountTag:$t}){\
        models:aiInferenceAdaptiveGroups(limit:1000,\(window)){dimensions{modelId} \
        sum{totalNeurons totalInputTokens totalOutputTokens totalInferenceTimeMs} count} \
        sources:aiInferenceAdaptiveGroups(limit:100,\(window)){dimensions{requestSource} sum{totalNeurons} count} \
        tags:aiInferenceAdaptiveGroups(limit:100,\(window)){dimensions{tag} sum{totalNeurons} count} \
        errors:aiInferenceAdaptiveGroups(limit:100,filter:{datetime_geq:$from,datetime_leq:$to,errorCode_gt:0}){dimensions{errorCode} count} \
        hourly:aiInferenceAdaptiveGroups(limit:48,\(window)){dimensions{datetimeHour} sum{totalNeurons}} \
        daily:aiInferenceAdaptiveGroups(limit:100,filter:{datetime_geq:$since,datetime_leq:$to}){dimensions{date} sum{totalNeurons}}}}}
        """
        let r: Viewer<AIAccounts> = try await graphql(query, variables: [
            "t": .string(accountID), "since": .string(GQLDate.time(since)),
            "from": .string(GQLDate.time(from)), "to": .string(GQLDate.time(to))])
        guard let a = r.viewer.accounts.first else { return .empty }
        return AIStats(
            models: a.models.map {
                AIUsage(model: $0.dimensions.modelId ?? "unknown", neurons: $0.sum?.totalNeurons ?? 0, requests: $0.count ?? 0,
                        inputTokens: Int64($0.sum?.totalInputTokens ?? 0), outputTokens: Int64($0.sum?.totalOutputTokens ?? 0),
                        inferenceMs: Int64($0.sum?.totalInferenceTimeMs ?? 0))
            },
            sources: a.sources.map { AIBreakdown(key: $0.dimensions.requestSource ?? "unknown", neurons: $0.sum?.totalNeurons ?? 0, requests: $0.count ?? 0) },
            tags: a.tags.map { AIBreakdown(key: $0.dimensions.tag ?? "", neurons: $0.sum?.totalNeurons ?? 0, requests: $0.count ?? 0) },
            errors: a.errors.map { AIBreakdown(key: String($0.dimensions.errorCode ?? 0), neurons: 0, requests: $0.count ?? 0) },
            hourly: a.hourly.map { AIHourly(hour: $0.dimensions.datetimeHour, neurons: $0.sum?.totalNeurons ?? 0) },
            daily: a.daily.map { AIDaily(date: $0.dimensions.date, neurons: $0.sum?.totalNeurons ?? 0) })
    }
}
