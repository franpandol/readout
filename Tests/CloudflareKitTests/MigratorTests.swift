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
