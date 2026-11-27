import os

/// Unified-logging categories shared by cfsync and the menu bar app.
///
/// Privacy policy:
/// - `.public`: section names, counts, durations, HTTP status codes, redacted API paths
///   (`CloudflareClient.redact`), `APIError` descriptions (already redacted), alert keys.
/// - `.private`: raw account/zone ids, alert bodies, file paths under the home directory.
/// - Never logged: the API token.
///
/// Watch with: `log stream --predicate 'subsystem == "com.fpandol.cloudflare-status-bar"' --level debug`
public enum Log {
    public static let subsystem = "com.fpandol.cloudflare-status-bar"

    public static let api = Logger(subsystem: subsystem, category: "api")
    public static let sync = Logger(subsystem: subsystem, category: "sync")
    public static let alerts = Logger(subsystem: subsystem, category: "alerts")
    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let cli = Logger(subsystem: subsystem, category: "cli")
}
