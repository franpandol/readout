import Testing
import Foundation
@testable import CloudflareKit

@Suite struct DatabasePathsTests {
    private static let home = URL(fileURLWithPath: "/Users/tester")

    @Test func envOverrideWins() {
        let url = DatabasePaths.databaseURL(environment: ["CFSYNC_DB": "/tmp/custom.sqlite"], home: Self.home)
        #expect(url.path == "/tmp/custom.sqlite")
    }

    @Test func defaultIsInApplicationSupport() {
        let url = DatabasePaths.databaseURL(environment: [:], home: Self.home, fileExists: { _ in false })
        #expect(url.path == "/Users/tester/Library/Application Support/Readout/cloudflare.sqlite")
    }

    @Test func legacyDatabaseIsUsedUntilReadoutExists() {
        let legacy = "/Users/tester/Library/Application Support/CloudflareStatusBar/cloudflare.sqlite"
        let url = DatabasePaths.databaseURL(environment: [:], home: Self.home, fileExists: { $0 == legacy })
        #expect(url.path == legacy)
    }

    @Test func readoutDatabaseWinsOverLegacy() {
        let url = DatabasePaths.databaseURL(environment: [:], home: Self.home, fileExists: { _ in true })
        #expect(url.path == "/Users/tester/Library/Application Support/Readout/cloudflare.sqlite")
    }
}
