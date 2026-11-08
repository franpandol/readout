import Testing
import Foundation
@testable import CloudflareKit

@Suite struct GraphQLClientTests {
    static func body(_ req: URLRequest) -> String { String(data: req.httpBody ?? Data(), encoding: .utf8) ?? "" }

    static let dailyJSON = #"""
    {"data":{"viewer":{"zones":[{"zoneTag":"z1","httpRequests1dGroups":[
      {"dimensions":{"date":"2026-11-07"},"sum":{"requests":100,"bytes":2000,"responseStatusMap":[{"edgeResponseStatus":200,"requests":90},{"edgeResponseStatus":404,"requests":4},{"edgeResponseStatus":502,"requests":6}]}}]}]}},"errors":null}
    """#

    @Test func trafficPostsAQueryWithBearerTokenAndComputesServerErrors() async throws {
        let seen = Recorder<URLRequest>()
        let client = makeStubbedClient { req in seen.add(req); return .json(Self.dailyJSON) }
        let points = try await client.zoneTrafficDaily(zoneIDs: ["z1"], since: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(points == [TrafficPoint(zoneTag: "z1", bucket: "2026-11-07", requests: 100, bytes: 2000, errors: 6)])
        let req = try #require(seen.all.first)
        #expect(req.httpMethod == "POST")
        #expect(req.url?.path.hasSuffix("/client/v4/graphql") == true)
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer test-token-123")
        #expect(!Self.body(req).lowercased().contains("mutation"))
    }

    @Test func zonesAreChunkedToTenPerQuery() async throws {
        let seen = Recorder<URLRequest>()
        let client = makeStubbedClient { req in seen.add(req); return .json(#"{"data":{"viewer":{"zones":[]}},"errors":null}"#) }
        let ids = (1...23).map { "zone\($0)" }
        _ = try await client.zoneTrafficDaily(zoneIDs: ids, since: Date())
        #expect(seen.all.count == 3)
    }

    @Test func emptyZoneListMakesNoRequest() async throws {
        let seen = Recorder<URLRequest>()
        let client = makeStubbedClient { req in seen.add(req); return .json("{}") }
        #expect(try await client.zoneTrafficDaily(zoneIDs: [], since: Date()).isEmpty)
        #expect(seen.all.isEmpty)
    }

    @Test func graphQLErrorsThrow() async {
        let client = makeStubbedClient { _ in .json(#"{"data":null,"errors":[{"message":"query too expensive"}]}"#) }
        do { _ = try await client.zoneTrafficDaily(zoneIDs: ["z"], since: Date()); Issue.record("expected throw") }
        catch let e as APIError { if case .api(let path, let m) = e { #expect(path == "/graphql" && m == ["query too expensive"]) } else { Issue.record("\(e)") } }
        catch { Issue.record("wrong error") }
    }

    @Test func accessErrorsMapToMissingPermission() async {
        let client = makeStubbedClient { _ in .json(#"{"data":null,"errors":[{"message":"zone 'x' does not have access to the path"}]}"#) }
        do { _ = try await client.r2Storage(accountID: "abc", from: Date(), to: Date()); Issue.record("expected throw") }
        catch let e as APIError { if case .forbidden(let path, _) = e { #expect(path == "/graphql") } else { Issue.record("\(e)") } }
        catch { Issue.record("wrong error") }
    }

    @Test func clientRefusesMutationsEvenIfAskedTo() async {
        let client = makeStubbedClient { _ in .json("{}") }
        await #expect(throws: APIError.self) {
            let _: Data? = try await client.rawGraphQL(query: "mutation { x }", variables: [:])
        }
    }

    @Test func hourlyTrafficUsesDatetimeRange() async throws {
        let seen = Recorder<URLRequest>()
        let client = makeStubbedClient { req in
            seen.add(req)
            return .json(#"{"data":{"viewer":{"zones":[{"zoneTag":"z1","httpRequests1hGroups":[{"dimensions":{"datetime":"2026-11-08T10:00:00Z"},"sum":{"requests":30,"bytes":600,"responseStatusMap":[{"edgeResponseStatus":500,"requests":3}]}}]}]}},"errors":null}"#)
        }
        let pts = try await client.zoneTrafficHourly(zoneIDs: ["z1"], from: Date(timeIntervalSince1970: 0), to: Date())
        #expect(pts == [TrafficPoint(zoneTag: "z1", bucket: "2026-11-08T10:00:00Z", requests: 30, bytes: 600, errors: 3)])
        #expect(Self.body(try #require(seen.all.first)).contains("datetime_geq"))
    }

    @Test func r2StorageAndOperationsDecode() async throws {
        let client = makeStubbedClient { req in
            Self.body(req).contains("r2StorageAdaptiveGroups")
                ? .json(#"{"data":{"viewer":{"accounts":[{"r2StorageAdaptiveGroups":[{"dimensions":{"bucketName":"media"},"max":{"payloadSize":5000,"metadataSize":100,"objectCount":7}}]}]}},"errors":null}"#)
                : .json(#"{"data":{"viewer":{"accounts":[{"r2OperationsAdaptiveGroups":[{"dimensions":{"actionType":"PutObject"},"sum":{"requests":42}}]}]}},"errors":null}"#)
        }
        let storage = try await client.r2Storage(accountID: "abc", from: Date(), to: Date())
        #expect(storage == [R2StorageUsage(bucket: "media", payloadBytes: 5000, metadataBytes: 100, objectCount: 7)])
        let ops = try await client.r2Operations(accountID: "abc", from: Date(), to: Date())
        #expect(ops == [R2OperationUsage(action: "PutObject", requests: 42)])
    }

    @Test func workersUsageDecodesDailyAndTotals() async throws {
        let client = makeStubbedClient { _ in
            .json(#"{"data":{"viewer":{"accounts":[{"workersInvocationsAdaptive":[{"dimensions":{"date":"2026-11-07","scriptName":"api"},"sum":{"requests":10,"errors":1,"cpuTimeUs":2500}}]}]}},"errors":null}"#)
        }
        let daily = try await client.workersDaily(accountID: "abc", since: Date())
        #expect(daily == [WorkerUsage(date: "2026-11-07", script: "api", requests: 10, errors: 1, cpuTimeUs: 2500)])
        let totals = try await client.workersTotals(accountID: "abc", from: Date(), to: Date())
        #expect(totals.first?.script == "api")
    }
}
