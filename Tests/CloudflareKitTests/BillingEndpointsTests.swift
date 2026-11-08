import Testing
import Foundation
@testable import CloudflareKit

@Suite struct BillingEndpointsTests {
    @Test func subscriptionsDecode() async throws {
        let client = makeStubbedClient { _ in
            .json(#"{"success":true,"errors":[],"result":[{"id":"s1","rate_plan":{"public_name":"R2 Paid"},"price":0,"currency":"USD","frequency":"monthly","state":"Paid","current_period_start":"2026-10-17T00:00:00Z","current_period_end":"2026-11-17T00:00:00Z"}]}"#)
        }
        let subs = try await client.subscriptions(accountID: "abc")
        #expect(subs.first?.ratePlan?.publicName == "R2 Paid")
        #expect(subs.first?.currentPeriodEnd == "2026-11-17T00:00:00Z")
        #expect(subs.first?.price == 0)
    }

    @Test func invoicesDecodeDecimalAmountsAndKeepNewest() async throws {
        let client = makeStubbedClient { _ in
            .json(#"{"success":true,"errors":[],"result":[{"id":"a","type":"invoice","occurred_at":"2026-09-26T10:00:00Z","amount_to_pay":10.44,"currency":"usd","status":"CLOSED"},{"id":"b","type":"invoice","occurred_at":"2026-10-26T10:36:55Z","amount_to_pay":10.46,"currency":"usd","status":"CLOSED"}],"result_info":{"page":1,"per_page":50}}"#)
        }
        let invoices = try await client.invoices(accountID: "abc")
        #expect(invoices.map(\.id) == ["b", "a"], "newest first")
        #expect(invoices.first?.amountToPay == 10.46)
    }

    @Test func billingPermissionErrorNamesEndpointWithoutAccountID() async {
        let client = makeStubbedClient { _ in .json(#"{"success":false,"errors":[{"message":"Authentication error"}]}"#, status: 403) }
        do { _ = try await client.subscriptions(accountID: "abc"); Issue.record("expected throw") }
        catch let e as APIError {
            if case .forbidden(let p, _) = e { #expect(p == "/accounts/{id}/subscriptions") } else { Issue.record("\(e)") }
        } catch { Issue.record("wrong error") }
    }
}
