import Testing
import Foundation
@testable import CloudflareKit

@Suite struct CloudflareClientTests {
    static let accountJSON = #"{"success":true,"errors":[],"result":{"id":"abc123","name":"Acme","type":"standard"}}"#

    @Test func sendsBearerTokenAndOnlyGET() async throws {
        let seen = Recorder<URLRequest>()
        let client = makeStubbedClient { req in seen.add(req); return .json(Self.accountJSON) }
        let account = try await client.account(id: "abc123")
        #expect(account.name == "Acme")
        let req = try #require(seen.all.first)
        #expect(req.httpMethod == "GET")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer test-token-123")
        #expect(req.url?.path.hasSuffix("/client/v4/accounts/abc123") == true)
    }

    @Test func redactMasksAccountAndZoneIDs() {
        #expect(CloudflareClient.redact("/accounts/abc123/workers/scripts") == "/accounts/{id}/workers/scripts")
        #expect(CloudflareClient.redact("/zones/z9f8e7/settings") == "/zones/{id}/settings")
        #expect(CloudflareClient.redact("/zones") == "/zones")
        #expect(CloudflareClient.redact("/user/tokens/verify") == "/user/tokens/verify")
    }

    @Test func verifyTokenDecodesStatus() async throws {
        let client = makeStubbedClient { _ in .json(#"{"success":true,"errors":[],"result":{"id":"t1","status":"active"}}"#) }
        let status = try await client.verifyToken(accountID: "abc123")
        #expect(status.status == "active")
        #expect(status.isActive)
    }

    @Test func paginatesZones() async throws {
        let calls = Recorder<String>()
        let client = makeStubbedClient { req in
            let page = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "page" }?.value ?? "1"
            calls.add(page)
            let zone = #"{"id":"z\#(page)","name":"z\#(page).com","status":"active","paused":false,"plan":{"name":"Free Website"}}"#
            return .json(#"{"success":true,"errors":[],"result":[\#(zone)],"result_info":{"page":\#(page),"per_page":1,"total_pages":2}}"#)
        }
        let zones = try await client.zones(accountID: "abc123")
        #expect(zones.map(\.name) == ["z1.com", "z2.com"])
        #expect(calls.all == ["1", "2"])
        #expect(zones[0].plan?.name == "Free Website")
    }

    @Test func workersListDecodes() async throws {
        let client = makeStubbedClient { _ in
            .json(#"{"success":true,"errors":[],"result":[{"id":"my-worker","modified_on":"2026-01-02T03:04:05Z","created_on":"2026-01-01T00:00:00Z"}]}"#)
        }
        let workers = try await client.workers(accountID: "abc123")
        #expect(workers.map(\.id) == ["my-worker"])
    }

    @Test func forbiddenExplainsMissingPermissionWithoutLeakingAccountID() async throws {
        let client = makeStubbedClient { _ in
            .json(#"{"success":false,"errors":[{"code":10000,"message":"Authentication error"}],"result":null}"#, status: 403)
        }
        do {
            _ = try await client.workers(accountID: "abc123")
            Issue.record("expected throw")
        } catch let error as APIError {
            guard case .forbidden(let path, _) = error else { Issue.record("wrong case \(error)"); return }
            #expect(path == "/accounts/{id}/workers/scripts")
            #expect(!"\(error)".contains("abc123"))
            #expect(!"\(error)".contains("test-token-123"))
            #expect("\(error)".localizedCaseInsensitiveContains("permission"))
        }
    }

    @Test func unauthorizedMapsToInvalidToken() async {
        let client = makeStubbedClient { _ in .json(#"{"success":false,"errors":[{"message":"Invalid API Token"}]}"#, status: 401) }
        await #expect(throws: APIError.self) { _ = try await client.account(id: "abc123") }
    }

    @Test func retriesOn429HonoringRetryAfterThenSucceeds() async throws {
        let count = Recorder<Int>()
        let sleeps = Recorder<TimeInterval>()
        let client = makeStubbedClient(sleeps: sleeps) { _ in
            count.add(1)
            if count.all.count == 1 { return .json("{}", status: 429, headers: ["Retry-After": "7"]) }
            return .json(Self.accountJSON)
        }
        _ = try await client.account(id: "abc123")
        #expect(count.all.count == 2)
        #expect(sleeps.all == [7])
    }

    @Test func givesUpAfterMaxRetriesWithRateLimited() async {
        let count = Recorder<Int>()
        let client = makeStubbedClient(maxRetries: 2) { _ in count.add(1); return .json("{}", status: 429, headers: ["Retry-After": "1"]) }
        do {
            _ = try await client.account(id: "abc123")
            Issue.record("expected throw")
        } catch let error as APIError {
            guard case .rateLimited(let retry) = error else { Issue.record("wrong case"); return }
            #expect(retry == 1)
        } catch { Issue.record("wrong error") }
        #expect(count.all.count == 3)
    }

    @Test func retries5xxWithExponentialBackoff() async throws {
        let count = Recorder<Int>()
        let sleeps = Recorder<TimeInterval>()
        let client = makeStubbedClient(sleeps: sleeps) { _ in
            count.add(1)
            return count.all.count < 3 ? .json("oops", status: 503) : .json(Self.accountJSON)
        }
        _ = try await client.account(id: "abc123")
        #expect(sleeps.all == [1, 2])
    }

    @Test func malformedJSONThrowsDecoding() async {
        let client = makeStubbedClient { _ in .json("not json") }
        do { _ = try await client.account(id: "abc123"); Issue.record("expected throw") }
        catch let e as APIError { if case .decoding = e {} else { Issue.record("wrong case \(e)") } }
        catch { Issue.record("wrong error") }
    }

    @Test func successFalseThrowsEvenOn200() async {
        let client = makeStubbedClient { _ in .json(#"{"success":false,"errors":[{"message":"nope"}],"result":null}"#) }
        await #expect(throws: APIError.self) { _ = try await client.account(id: "abc123") }
    }

    @Test func rejectsAccountIDsThatCouldInjectPathSegments() async {
        let client = makeStubbedClient { _ in .json(Self.accountJSON) }
        await #expect(throws: APIError.self) { _ = try await client.account(id: "../user") }
    }

    @Test func transportErrorsAreWrapped() async {
        let client = makeStubbedClient { _ in throw URLError(.notConnectedToInternet) }
        do { _ = try await client.account(id: "abc123"); Issue.record("expected throw") }
        catch let e as APIError { if case .transport = e {} else { Issue.record("wrong case \(e)") } }
        catch { Issue.record("wrong error") }
    }
}
