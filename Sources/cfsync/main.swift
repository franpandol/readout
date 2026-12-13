import Foundation
import os
import CloudflareKit

let version = AppVersion.current
let args = Array(CommandLine.arguments.dropFirst())

func usage() {
    print("""
    cfsync \(version) — read-only Cloudflare collector for Readout

    Usage: cfsync <command>
      sync [--force]  fetch Cloudflare data into the local SQLite database;
                      usage/billing sections are throttled unless --force
      agent install   run `cfsync sync` every 5 minutes as a launchd agent (~/Library/LaunchAgents)
      agent uninstall stop and remove the launchd agent
      agent status    show whether the agent is loaded and its last exit code
      verify      check the API token and list the accounts it can access
      migrate     create/upgrade the local database
      status      show the most recent sync run and per-section results
      version     print version
    Config: ~/.config/cfsync/.env (CLOUDFLARE_API_TOKEN, optional CLOUDFLARE_ACCOUNT_ID, chmod 600).
            Environment variables override the file. CFSYNC_DB overrides the database path.
    """)
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    Log.cli.error("\(message, privacy: .public)")
    FileHandle.standardError.write(Data("cfsync: \(message)\n".utf8))
    exit(code)
}

func openDatabase(readOnly: Bool = false) throws -> SQLiteDatabase {
    let url = DatabasePaths.databaseURL()
    if !readOnly { try DatabasePaths.ensureParentDirectory(of: url) }
    let db = try SQLiteDatabase(path: url.path, readOnly: readOnly)
    if !readOnly { try Migrator.migrate(db) }
    return db
}

@discardableResult
func launchctl(_ arguments: [String], quiet: Bool = false) -> (status: Int32, output: String) {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = quiet ? FileHandle.nullDevice : pipe
    do { try process.run() } catch { return (-1, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

func agentCommand(_ sub: String?) throws {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let plistURL = LaunchAgent.plistURL(home: home)
    let domain = "gui/\(getuid())"
    let service = "\(domain)/\(LaunchAgent.label)"
    switch sub {
    case "install":
        guard let resolved = Bundle.main.executableURL?.resolvingSymlinksInPath() else { fail("cannot locate the cfsync executable") }
        let exe = URL(fileURLWithPath: LaunchAgent.stableExecutablePath(resolved.path))
        if LaunchAgent.isDevBuild(path: exe.path) {
            fail("refusing to schedule a binary inside .build (\(exe.path)); run `make install-agent` instead")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: LaunchAgent.logURL(home: home).deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try LaunchAgent.plist(executable: exe, home: home,
                                         dbOverride: ProcessInfo.processInfo.environment["CFSYNC_DB"])
        try data.write(to: plistURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: plistURL.path)
        launchctl(["bootout", service], quiet: true)   // fine if it was not loaded
        let result = launchctl(["bootstrap", domain, plistURL.path])
        guard result.status == 0 else {
            Log.cli.error("agent install failed: \(result.output, privacy: .public)")
            fail("launchctl bootstrap failed (\(result.status)): \(result.output)")
        }
        Log.cli.notice("agent installed, running \(exe.path, privacy: .private) every \(LaunchAgent.defaultInterval)s")
        print("✓ launchd agent \(LaunchAgent.label) installed: runs `\(exe.path) sync` every \(LaunchAgent.defaultInterval / 60) min")
        print("  failures are logged to \(LaunchAgent.logURL(home: home).path)")

    case "uninstall":
        launchctl(["bootout", service], quiet: true)
        if FileManager.default.fileExists(atPath: plistURL.path) {
            try FileManager.default.removeItem(at: plistURL)
        }
        Log.cli.notice("agent uninstalled")
        print("✓ launchd agent \(LaunchAgent.label) removed")

    case "status":
        let installed = FileManager.default.fileExists(atPath: plistURL.path)
        print("plist:  \(installed ? plistURL.path : "not installed")")
        let result = launchctl(["print", service], quiet: true)
        guard result.status == 0 else { print("loaded: no"); break }
        print("loaded: yes")
        let wanted = ["state =", "runs =", "last exit code =", "run interval ="]
        for line in result.output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if wanted.contains(where: trimmed.hasPrefix) { print("  \(trimmed)") }
        }
        print("log:    \(LaunchAgent.logURL(home: home).path)")

    default:
        fail("usage: cfsync agent install|uninstall|status", code: 64)
    }
}

do {
    switch args.first {
    case "version":
        print(version)

    case "migrate":
        let db = try openDatabase()
        print("Database ready at \(DatabasePaths.databaseURL().path) (schema v\(try db.userVersion()))")

    case "verify":
        let config = try Config.load()
        let client = CloudflareClient(token: config.token)
        let accountID = try await AccountResolver.resolve(configured: config.accountID, client: client)
        let status = try await client.verifyToken(accountID: accountID)
        let account = try await client.account(id: accountID)
        print("Token \(status.status) for account \"\(account.name)\"")
        if !status.isActive { exit(2) }

    case "sync":
        let config = try Config.load()
        let db = try openDatabase()
        let client = CloudflareClient(token: config.token)
        let accountID = try await AccountResolver.resolve(configured: config.accountID, client: client)
        let summary = await SyncService(client: client, db: db).run(accountID: accountID, force: args.contains("--force"))
        if summary.success {
            Log.cli.notice("sync ok")
            print("sync ok")
        } else {
            for (section, message) in summary.failures.sorted(by: { $0.key < $1.key }) {
                FileHandle.standardError.write(Data("cfsync: \(section): \(message)\n".utf8))
            }
            exit(1)
        }

    case "status":
        let snap = try SnapshotReader(db: try openDatabase(readOnly: true)).read()
        guard let run = snap.lastRun else { print("no sync runs yet"); break }
        print("last run:     \(run.startedAt)  \(run.success ? "ok" : "FAILED")")
        print("last success: \(snap.lastSuccess.map { "\($0.startedAt)" } ?? "never")")
        print("account:      \(snap.account?.name ?? "-")  zones: \(snap.zones.count)  workers: \(snap.workers.count)")
        for (name, s) in snap.sections.sorted(by: { $0.key < $1.key }) {
            print("  \(name): \(s.ok ? "ok" : "error — \(s.error ?? "")")")
        }

    case "agent":
        try agentCommand(args.dropFirst().first)

    default:
        usage()
        exit(args.isEmpty ? 0 : 64)
    }
} catch {
    fail("\(error)")
}
