import Testing
import Foundation
@testable import CloudflareKit

@Suite struct EnvFileTests {
    private func tempFile(_ contents: String, mode: Int = 0o600) throws -> String {
        let path = NSTemporaryDirectory() + "env-\(UUID().uuidString)"
        FileManager.default.createFile(atPath: path, contents: Data(contents.utf8),
                                       attributes: [.posixPermissions: mode])
        return path
    }

    @Test func parsesKeysCommentsQuotesAndExport() {
        let parsed = EnvFile.parse("""
        # comment
        CLOUDFLARE_API_TOKEN=abc123
        export CLOUDFLARE_ACCOUNT_ID="acct 1"
        EMPTY=
        SINGLE='x=y'

        """)
        #expect(parsed["CLOUDFLARE_API_TOKEN"] == "abc123")
        #expect(parsed["CLOUDFLARE_ACCOUNT_ID"] == "acct 1")
        #expect(parsed["EMPTY"] == "")
        #expect(parsed["SINGLE"] == "x=y")
        #expect(parsed.count == 4)
    }

    @Test func loadsConfigFromSecureFile() throws {
        let path = try tempFile("CLOUDFLARE_API_TOKEN=tok\nCLOUDFLARE_ACCOUNT_ID=acc\n")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let config = try Config.load(path: path, environment: [:])
        #expect(config.token == "tok")
        #expect(config.accountID == "acc")
    }

    @Test func environmentVariableOverridesFile() throws {
        let path = try tempFile("CLOUDFLARE_API_TOKEN=fromfile\n")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let config = try Config.load(path: path, environment: ["CLOUDFLARE_API_TOKEN": "fromenv"])
        #expect(config.token == "fromenv")
        #expect(config.accountID == nil)
    }

    @Test func rejectsGroupOrWorldReadableFile() throws {
        let path = try tempFile("CLOUDFLARE_API_TOKEN=tok\n", mode: 0o644)
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(throws: ConfigError.self) { try Config.load(path: path, environment: [:]) }
    }

    @Test func missingTokenFails() throws {
        let path = try tempFile("OTHER=1\n")
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(throws: ConfigError.self) { try Config.load(path: path, environment: [:]) }
    }

    @Test func missingFileWithEnvTokenStillWorks() throws {
        let config = try Config.load(path: "/nonexistent/.env", environment: ["CLOUDFLARE_API_TOKEN": "t"])
        #expect(config.token == "t")
    }

    @Test func descriptionNeverContainsToken() {
        let config = Config(token: "supersecret", accountID: "acc")
        #expect(!"\(config)".contains("supersecret"))
        #expect(!String(reflecting: config).contains("supersecret"))
    }
}
