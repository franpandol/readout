import Foundation
import CloudflareKit

let version = "0.3.0"
let args = Array(CommandLine.arguments.dropFirst())

func usage() {
    print("""
    cfsync \(version) — read-only Cloudflare collector for CloudflareStatusBar

    Usage: cfsync <command>
      sync [--force]  fetch Cloudflare data into the local SQLite database (run from cron);
                      usage/billing sections are throttled unless --force
      verify      check the API token and list the accounts it can access
      migrate     create/upgrade the local database
      status      show the most recent sync run and per-section results
      version     print version
    Config: ~/.config/cfsync/.env (CLOUDFLARE_API_TOKEN, optional CLOUDFLARE_ACCOUNT_ID, chmod 600).
            Environment variables override the file. CFSYNC_DB overrides the database path.
    """)
}

func fail(_ message: String, code: Int32 = 1) -> Never {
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

    default:
        usage()
        exit(args.isEmpty ? 0 : 64)
    }
} catch {
    fail("\(error)")
}
