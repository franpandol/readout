import Foundation

public struct SyncRun: Sendable, Equatable {
    public let startedAt: Date
    public let finishedAt: Date
    public let success: Bool
    public let error: String?
}

public struct SyncRunStore: Sendable {
    let db: SQLiteDatabase
    public init(db: SQLiteDatabase) { self.db = db }

    public func record(startedAt: Date, finishedAt: Date, error: String?) throws {
        try db.execute(
            "INSERT INTO sync_runs (started_at, finished_at, success, error) VALUES (?, ?, ?, ?)",
            [.real(startedAt.timeIntervalSince1970), .real(finishedAt.timeIntervalSince1970),
             .int(error == nil ? 1 : 0), error.map { .text($0) } ?? .null]
        )
        // Keep the table small: retain the most recent 500 runs.
        try db.execute("DELETE FROM sync_runs WHERE id <= (SELECT MAX(id) FROM sync_runs) - 500")
    }

    public func latest() throws -> SyncRun? {
        try fetch("SELECT * FROM sync_runs ORDER BY started_at DESC, id DESC LIMIT 1")
    }

    public func lastSuccess() throws -> SyncRun? {
        try fetch("SELECT * FROM sync_runs WHERE success = 1 ORDER BY started_at DESC, id DESC LIMIT 1")
    }

    private func fetch(_ sql: String) throws -> SyncRun? {
        guard let r = try db.query(sql).first,
              let s = r.real("started_at"), let f = r.real("finished_at"), let ok = r.int("success")
        else { return nil }
        return SyncRun(startedAt: Date(timeIntervalSince1970: s), finishedAt: Date(timeIntervalSince1970: f),
                       success: ok == 1, error: r.text("error"))
    }
}

public enum Staleness {
    public static func isStale(lastSuccess: Date?, now: Date, maxAge: TimeInterval) -> Bool {
        guard let lastSuccess else { return true }
        return now.timeIntervalSince(lastSuccess) > maxAge
    }
}
