import Foundation

public struct Snapshot: Sendable {
    public struct Account: Sendable, Equatable { public let id: String, name: String, type: String? }
    public struct ZoneRow: Sendable, Equatable { public let id: String, name: String, status: String, paused: Bool, plan: String? }
    public struct WorkerRow: Sendable, Equatable { public let name: String, modifiedOn: String? }
    public struct Section: Sendable, Equatable { public let ok: Bool, error: String?, updatedAt: Date }

    public let account: Account?
    public let zones: [ZoneRow]
    public let workers: [WorkerRow]
    public let sections: [String: Section]
    public let lastRun: SyncRun?
    public let lastSuccess: SyncRun?
}

/// What the menu bar app uses: a pure read of the local database.
public struct SnapshotReader: Sendable {
    let db: SQLiteDatabase
    public init(db: SQLiteDatabase) { self.db = db }

    public func read() throws -> Snapshot {
        let account = try db.query("SELECT id,name,type FROM account LIMIT 1").first.flatMap { r -> Snapshot.Account? in
            guard let id = r.text("id"), let name = r.text("name") else { return nil }
            return .init(id: id, name: name, type: r.text("type"))
        }
        let zones = try db.query("SELECT id,name,status,paused,plan FROM zones ORDER BY name").compactMap { r -> Snapshot.ZoneRow? in
            guard let id = r.text("id"), let name = r.text("name"), let st = r.text("status") else { return nil }
            return .init(id: id, name: name, status: st, paused: r.int("paused") == 1, plan: r.text("plan"))
        }
        let workers = try db.query("SELECT name,modified_on FROM workers ORDER BY name").compactMap { r -> Snapshot.WorkerRow? in
            r.text("name").map { .init(name: $0, modifiedOn: r.text("modified_on")) }
        }
        var sections: [String: Snapshot.Section] = [:]
        for r in try db.query("SELECT section,ok,error,updated_at FROM section_status") {
            if let s = r.text("section"), let ok = r.int("ok"), let t = r.real("updated_at") {
                sections[s] = .init(ok: ok == 1, error: r.text("error"), updatedAt: Date(timeIntervalSince1970: t))
            }
        }
        let store = SyncRunStore(db: db)
        return Snapshot(account: account, zones: zones, workers: workers, sections: sections,
                        lastRun: try store.latest(), lastSuccess: try store.lastSuccess())
    }
}
