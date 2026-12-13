import Testing
import Foundation
@testable import CloudflareKit

@Suite struct LaunchAgentTests {
    let home = URL(fileURLWithPath: "/Users/tester")
    let exe = URL(fileURLWithPath: "/Users/tester/.local/bin/cfsync")

    private func decode(_ data: Data) throws -> [String: Any] {
        try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func pathsComeFromHome() {
        #expect(LaunchAgent.plistURL(home: home).path == "/Users/tester/Library/LaunchAgents/com.fpandol.cfsync.plist")
        #expect(LaunchAgent.logURL(home: home).path == "/Users/tester/Library/Logs/cfsync.log")
    }

    @Test func plistRunsSyncEveryFiveMinutesInTheBackground() throws {
        let p = try decode(try LaunchAgent.plist(executable: exe, home: home))
        #expect(p["Label"] as? String == "com.fpandol.cfsync")
        #expect(p["ProgramArguments"] as? [String] == ["/Users/tester/.local/bin/cfsync", "sync"])
        #expect(p["StartInterval"] as? Int == 300)
        #expect(p["RunAtLoad"] as? Bool == true)
        #expect(p["ProcessType"] as? String == "Background")
        #expect(p["LowPriorityIO"] as? Bool == true)
        #expect(p["StandardOutPath"] as? String == "/dev/null")
        #expect(p["StandardErrorPath"] as? String == "/Users/tester/Library/Logs/cfsync.log")
        #expect(p["EnvironmentVariables"] == nil)
    }

    @Test func customInterval() throws {
        let p = try decode(try LaunchAgent.plist(executable: exe, home: home, interval: 600))
        #expect(p["StartInterval"] as? Int == 600)
    }

    @Test func databaseOverrideIsCarriedOnlyWhenSet() throws {
        let p = try decode(try LaunchAgent.plist(executable: exe, home: home, dbOverride: "/tmp/x.sqlite"))
        #expect((p["EnvironmentVariables"] as? [String: String]) == ["CFSYNC_DB": "/tmp/x.sqlite"])
        let empty = try decode(try LaunchAgent.plist(executable: exe, home: home, dbOverride: ""))
        #expect(empty["EnvironmentVariables"] == nil)
    }

    @Test func plistNeverContainsTheToken() throws {
        let data = try LaunchAgent.plist(executable: exe, home: home, dbOverride: "/tmp/x.sqlite")
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(!text.contains("CLOUDFLARE_API_TOKEN"))
    }

    @Test func detectsDevBuilds() {
        #expect(LaunchAgent.isDevBuild(path: "/Users/tester/projects/x/.build/release/cfsync"))
        #expect(LaunchAgent.isDevBuild(path: "/Users/tester/projects/x/.build/arm64-apple-macosx/debug/cfsync"))
        #expect(!LaunchAgent.isDevBuild(path: "/Users/tester/.local/bin/cfsync"))
    }

    @Test func homebrewCellarPathBecomesTheStableOptPath() {
        #expect(LaunchAgent.stableExecutablePath("/opt/homebrew/Cellar/readout/0.4.1/bin/cfsync")
                == "/opt/homebrew/opt/readout/bin/cfsync")
        #expect(LaunchAgent.stableExecutablePath("/usr/local/Cellar/readout/0.4.1_1/bin/cfsync")
                == "/usr/local/opt/readout/bin/cfsync")
    }

    @Test func otherPathsAreLeftAlone() {
        #expect(LaunchAgent.stableExecutablePath("/Users/tester/.local/bin/cfsync") == "/Users/tester/.local/bin/cfsync")
    }
}
