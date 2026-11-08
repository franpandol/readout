import Testing
import Foundation
@testable import CloudflareKit

@Suite struct ResourceEndpointsTests {
    static func ok(_ result: String, info: String? = nil) -> StubResponse {
        .json(#"{"success":true,"errors":[],"result":\#(result)\#(info.map { ",\"result_info\":" + $0 } ?? "")}"#)
    }

    @Test func pagesProjectsDecodeLatestDeployment() async throws {
        let client = makeStubbedClient { _ in
            Self.ok(#"[{"id":"p1","name":"site","subdomain":"site.pages.dev","production_branch":"main","latest_deployment":{"id":"d1","environment":"production","url":"https://d1.site.pages.dev","created_on":"2026-09-28T22:04:00Z","latest_stage":{"name":"deploy","status":"success"}}},{"id":"p2","name":"empty","subdomain":"empty.pages.dev","latest_deployment":null}]"#
            , info: #"{"page":1,"per_page":50,"total_pages":1}"#)
        }
        let projects = try await client.pagesProjects(accountID: "abc")
        #expect(projects.map(\.name) == ["site", "empty"])
        #expect(projects[0].latestDeployment?.latestStage?.status == "success")
        #expect(projects[0].latestDeployment?.environment == "production")
        #expect(projects[1].latestDeployment == nil)
    }

    @Test func r2BucketsUnwrapObjectResultAndRequestLargePage() async throws {
        let seen = Recorder<URL>()
        let client = makeStubbedClient { req in
            seen.add(req.url!)
            return Self.ok(#"{"buckets":[{"name":"media","creation_date":"2026-01-01T00:00:00Z"},{"name":"backups","creation_date":"2026-02-01T00:00:00Z"}]}"#)
        }
        let buckets = try await client.r2Buckets(accountID: "abc")
        #expect(buckets.map(\.name) == ["media", "backups"])
        #expect(seen.all.first?.query?.contains("per_page=1000") == true)
    }

    @Test func tunnelsExcludeDeletedAndDecodeStatus() async throws {
        let seen = Recorder<URL>()
        let client = makeStubbedClient { req in
            seen.add(req.url!)
            return Self.ok(#"[{"id":"t1","name":"home","status":"healthy","created_at":"2026-01-01T00:00:00Z"},{"id":"t2","name":"lab","status":"down"}]"#,
                           info: #"{"page":1,"per_page":50,"total_pages":1}"#)
        }
        let tunnels = try await client.tunnels(accountID: "abc")
        #expect(tunnels.map(\.status) == ["healthy", "down"])
        #expect(seen.all.first?.query?.contains("is_deleted=false") == true)
    }

    @Test func d1DatabasesDecodeOptionalSize() async throws {
        let client = makeStubbedClient { _ in
            Self.ok(#"[{"uuid":"u1","name":"app","created_at":"2026-01-01T00:00:00Z","file_size":4096,"num_tables":3},{"uuid":"u2","name":"bare"}]"#,
                    info: #"{"page":1,"per_page":50,"total_pages":1}"#)
        }
        let dbs = try await client.d1Databases(accountID: "abc")
        #expect(dbs.map(\.name) == ["app", "bare"])
        #expect(dbs[0].fileSize == 4096)
        #expect(dbs[1].fileSize == nil)
    }

    @Test func kvNamespacesDecode() async throws {
        let client = makeStubbedClient { _ in
            Self.ok(#"[{"id":"k1","title":"CACHE"}]"#, info: #"{"page":1,"per_page":50,"total_pages":1}"#)
        }
        #expect(try await client.kvNamespaces(accountID: "abc").map(\.title) == ["CACHE"])
    }

    @Test func missingScopeOnTunnelsNamesTheEndpoint() async {
        let client = makeStubbedClient { _ in .json(#"{"success":false,"errors":[{"message":"Authentication error"}]}"#, status: 403) }
        do { _ = try await client.tunnels(accountID: "abc"); Issue.record("expected throw") }
        catch let e as APIError {
            guard case .forbidden(let path, _) = e else { Issue.record("wrong case"); return }
            #expect(path == "/accounts/{id}/cfd_tunnel")
        } catch { Issue.record("wrong error") }
    }

    /// Found against the live API: Pages rejects per_page above 10 ("Invalid list options").
    @Test func pagesUsesItsMaximumPageSizeOfTen() async throws {
        let seen = Recorder<URL>()
        let client = makeStubbedClient { req in
            seen.add(req.url!)
            return Self.ok("[]", info: #"{"page":1,"per_page":10,"total_pages":1}"#)
        }
        _ = try await client.pagesProjects(accountID: "abc")
        #expect(seen.all.first?.query?.contains("per_page=10") == true)
        #expect(seen.all.first?.query?.contains("per_page=50") == false)
    }
}
