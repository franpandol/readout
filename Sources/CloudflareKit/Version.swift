/// Product version shared by cfsync and the menu bar app.
///
/// The repo-root `VERSION` file is the source of truth. `current` and `MARKETING_VERSION` in
/// `project.yml` mirror it; `VersionTests` fails if they drift. Change all three with
/// `make set-version V=x.y.z`.
public enum AppVersion {
    public static let current = "0.4.0"

    /// "0.4.0 (57)" for the app's bundle values; the build number is omitted when absent.
    public static func display(short: String?, build: String?) -> String {
        guard let short, !short.isEmpty else { return "unknown" }
        guard let build, !build.isEmpty else { return short }
        return "\(short) (\(build))"
    }
}
