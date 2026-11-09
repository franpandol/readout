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
            struct Group: Decodable, Sendable {
                struct Dim: Decodable, Sendable { let modelId: String? }
                struct Sum: Decodable, Sendable { let totalNeurons: Double? }
                let dimensions: Dim
                let sum: Sum
                let count: Int64?
            }
            let aiInferenceAdaptiveGroups: [Group]
        }
        let accounts: [Account]
    }

    /// Neurons and request counts per model between `from` and `to`.
    public func workersAIUsage(accountID: String, from: Date, to: Date) async throws -> [AIUsage] {
        let query = """
        query($t:String!,$from:Time!,$to:Time!){viewer{accounts(filter:{accountTag:$t}){\
        aiInferenceAdaptiveGroups(limit:1000,filter:{datetime_geq:$from,datetime_leq:$to}){dimensions{modelId} \
        sum{totalNeurons} count}}}}
        """
        let r: Viewer<AIAccounts> = try await graphql(query, variables: [
            "t": .string(accountID), "from": .string(GQLDate.time(from)), "to": .string(GQLDate.time(to))])
        return (r.viewer.accounts.first?.aiInferenceAdaptiveGroups ?? []).map {
            AIUsage(model: $0.dimensions.modelId ?? "unknown", neurons: $0.sum.totalNeurons ?? 0, requests: $0.count ?? 0)
        }
    }
}
