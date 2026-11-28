import Foundation
import Testing
@testable import CloudflareKit

/// The repo-root `VERSION` file is the single source of truth; these tests fail if any mirror drifts.
/// Use `make set-version V=x.y.z` to change it everywhere at once.
@Suite struct VersionTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func read(_ name: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(name), encoding: .utf8)
    }

    private static func versionFile() throws -> String {
        try read("VERSION").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func versionFileIsSemver() throws {
        let version = try Self.versionFile()
        #expect(version.wholeMatch(of: /\d+\.\d+\.\d+/) != nil, "VERSION is not x.y.z: \(version)")
    }

    @Test func swiftConstantMatchesVersionFile() throws {
        let expected = try Self.versionFile()
        #expect(AppVersion.current == expected)
    }

    @Test func projectMarketingVersionMatchesVersionFile() throws {
        let yml = try Self.read("project.yml")
        let expected = try Self.versionFile()
        #expect(yml.contains("MARKETING_VERSION: \"\(expected)\""))
    }

    @Test func infoPlistTakesVersionsFromBuildSettings() throws {
        // XcodeGen otherwise writes its defaults ("1.0" / "1") into the generated Info.plist.
        let yml = try Self.read("project.yml")
        #expect(yml.contains("CFBundleShortVersionString: \"$(MARKETING_VERSION)\""))
        #expect(yml.contains("CFBundleVersion: \"$(CURRENT_PROJECT_VERSION)\""))
    }

    @Test func displayIncludesBuildNumber() {
        #expect(AppVersion.display(short: "0.4.0", build: "57") == "0.4.0 (57)")
    }

    @Test func displayOmitsMissingOrEmptyBuild() {
        #expect(AppVersion.display(short: "0.4.0", build: nil) == "0.4.0")
        #expect(AppVersion.display(short: "0.4.0", build: "") == "0.4.0")
    }

    @Test func displayHandlesMissingVersion() {
        #expect(AppVersion.display(short: nil, build: "3") == "unknown")
    }
}
