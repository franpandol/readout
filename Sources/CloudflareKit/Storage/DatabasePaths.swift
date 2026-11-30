import Foundation

public enum DatabasePaths {
    public static let directoryName = "Readout"
    public static let legacyDirectoryName = "CloudflareStatusBar"

    /// `CFSYNC_DB` overrides. Otherwise `~/Library/Application Support/Readout/cloudflare.sqlite`.
    /// A database left in the previous `CloudflareStatusBar` folder is used until one exists under Readout.
    public static func databaseURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL {
        if let override = environment["CFSYNC_DB"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        let current = databaseURL(directory: directoryName, home: home)
        if fileExists(current.path) { return current }
        let legacy = databaseURL(directory: legacyDirectoryName, home: home)
        if fileExists(legacy.path) { return legacy }
        return current
    }

    public static func ensureParentDirectory(of url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }

    private static func databaseURL(directory: String, home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/\(directory)/cloudflare.sqlite")
    }
}
