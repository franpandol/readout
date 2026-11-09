import Foundation

public enum MigrationError: Error, CustomStringConvertible, Sendable {
    case databaseNewerThanApp(found: Int, supported: Int)
    public var description: String {
        switch self {
        case .databaseNewerThanApp(let f, let s):
            return "Database schema v\(f) is newer than supported v\(s). Update the app/cfsync."
        }
    }
}

/// Ordered schema migrations; index + 1 == schema version (stored in PRAGMA user_version).
public enum Migrator {
    public static let migrations: [String] = [
        """
        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE sync_runs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            started_at REAL NOT NULL,
            finished_at REAL NOT NULL,
            success INTEGER NOT NULL,
            error TEXT
        );
        CREATE INDEX idx_sync_runs_started ON sync_runs(started_at);
        """,
        v2,
        v3,
        v4,
        v5,
    ]

    public static func migrate(_ db: SQLiteDatabase) throws {
        let current = try db.userVersion()
        guard current <= migrations.count else {
            throw MigrationError.databaseNewerThanApp(found: current, supported: migrations.count)
        }
        for version in current..<migrations.count {
            try db.transaction {
                // Multi-statement scripts: split on ';' (migrations contain no literals with ';').
                for stmt in migrations[version].split(separator: ";") {
                    let sql = stmt.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !sql.isEmpty { try db.execute(sql) }
                }
                try db.execute("PRAGMA user_version = \(version + 1)")
            }
        }
    }
}
