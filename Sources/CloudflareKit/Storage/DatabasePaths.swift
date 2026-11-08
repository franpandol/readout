import Foundation

public enum DatabasePaths {
    /// `CFSYNC_DB` overrides; otherwise ~/Library/Application Support/CloudflareStatusBar/cloudflare.sqlite
    public static func databaseURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = environment["CFSYNC_DB"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CloudflareStatusBar/cloudflare.sqlite")
    }

    public static func ensureParentDirectory(of url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }
}
