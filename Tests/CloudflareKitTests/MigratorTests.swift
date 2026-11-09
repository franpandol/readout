import Testing
import Foundation
@testable import CloudflareKit

@Suite struct MigratorTests {
    @Test func freshDatabaseReachesLatestVersion() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try Migrator.migrate(db)
        #expect(try db.userVersion() == Migrator.migrations.count)
        let tables = try db.query("SELECT name FROM sqlite_master WHERE type='table'").compactMap { $0.text("name") }
        #expect(tables.contains("sync_runs"))
        #expect(tables.contains("meta"))
    }

    @Test func migrateIsIdempotent() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try Migrator.migrate(db)
        try Migrator.migrate(db)
        #expect(try db.userVersion() == Migrator.migrations.count)
    }

    @Test func refusesDatabaseNewerThanApp() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try db.execute("PRAGMA user_version = 999")
        #expect(throws: MigrationError.self) { try Migrator.migrate(db) }
    }
}

@Suite struct SnapshotSchemaCheckTests {
    @Test func readerReportsOutdatedSchemaInsteadOfFailingOnMissingTables() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        for stmt in Migrator.migrations.prefix(4) {
            for s in stmt.split(separator: ";") where !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try db.execute(String(s))
            }
        }
        try db.execute("PRAGMA user_version = 4")
        do {
            _ = try SnapshotReader(db: db).read()
            Issue.record("expected schemaOutdated")
        } catch let SnapshotError.schemaOutdated(found, required) {
            #expect(found == 4)
            #expect(required == Migrator.migrations.count)
        }
    }

    @Test func readerReportsNewerSchema() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try db.execute("PRAGMA user_version = 999")
        #expect(throws: SnapshotError.self) { try SnapshotReader(db: db).read() }
    }

    @Test func readerReadsCurrentSchema() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try Migrator.migrate(db)
        #expect(throws: Never.self) { try SnapshotReader(db: db).read() }
    }
}
