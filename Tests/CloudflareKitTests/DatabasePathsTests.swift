import Testing
import Foundation
@testable import CloudflareKit

@Suite struct DatabasePathsTests {
    @Test func envOverrideWins() {
        let url = DatabasePaths.databaseURL(environment: ["CFSYNC_DB": "/tmp/custom.sqlite"])
        #expect(url.path == "/tmp/custom.sqlite")
    }

    @Test func defaultIsInApplicationSupport() {
        let url = DatabasePaths.databaseURL(environment: [:])
        #expect(url.path.hasSuffix("Library/Application Support/CloudflareStatusBar/cloudflare.sqlite"))
    }
}
