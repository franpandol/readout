import Foundation

/// The per-user launchd job that runs `cfsync sync` on a schedule.
/// Pure: builds paths and the plist; `cfsync agent` does the file writing and `launchctl` calls.
public enum LaunchAgent {
    public static let label = "com.fpandol.cfsync"
    public static let defaultInterval = 300

    public static func plistURL(home: URL) -> URL {
        home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    public static func logURL(home: URL) -> URL {
        home.appendingPathComponent("Library/Logs/cfsync.log")
    }

    /// Only failures (stderr) go to the log file, so it stays small; successes are in the
    /// unified log and the database. The token is never placed here: cfsync reads its own .env file.
    public static func plist(
        executable: URL, home: URL, interval: Int = defaultInterval, dbOverride: String? = nil
    ) throws -> Data {
        var dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable.path, "sync"],
            "StartInterval": interval,
            "RunAtLoad": true,
            "ProcessType": "Background",
            "LowPriorityIO": true,
            "StandardOutPath": "/dev/null",
            "StandardErrorPath": logURL(home: home).path,
        ]
        if let dbOverride, !dbOverride.isEmpty {
            dict["EnvironmentVariables"] = ["CFSYNC_DB": dbOverride]
        }
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    /// Homebrew installs into `Cellar/<formula>/<version>/`, which an upgrade removes. `opt/<formula>`
    /// always points at the current version, so schedule that instead.
    public static func stableExecutablePath(_ path: String) -> String {
        path.replacingOccurrences(of: "/Cellar/([^/]+)/[^/]+/", with: "/opt/$1/", options: .regularExpression)
    }

    /// A binary inside SwiftPM's `.build` directory disappears on `swift package clean`; never schedule it.
    public static func isDevBuild(path: String) -> Bool {
        path.contains("/.build/")
    }
}
