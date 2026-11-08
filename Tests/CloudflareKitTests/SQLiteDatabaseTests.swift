import Testing
import Foundation
@testable import CloudflareKit

@Suite struct SQLiteDatabaseTests {
    @Test func executesAndQueriesRows() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try db.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT, score REAL, note TEXT)")
        try db.execute("INSERT INTO t (name, score, note) VALUES (?, ?, ?)",
                       [.text("a"), .real(1.5), .null])
        let rows = try db.query("SELECT id, name, score, note FROM t")
        #expect(rows.count == 1)
        #expect(rows[0].int("id") == 1)
        #expect(rows[0].text("name") == "a")
        #expect(rows[0].real("score") == 1.5)
        #expect(rows[0].text("note") == nil)
    }

    @Test func transactionRollsBackOnError() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try db.execute("CREATE TABLE t (id INTEGER PRIMARY KEY)")
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            try db.transaction {
                try db.execute("INSERT INTO t (id) VALUES (1)")
                throw Boom()
            }
        }
        #expect(try db.query("SELECT * FROM t").isEmpty)
    }

    @Test func invalidSQLThrowsWithMessage() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        do {
            try db.execute("NOT SQL")
            Issue.record("expected throw")
        } catch let error as SQLiteError {
            #expect(!error.message.isEmpty)
        }
    }

    @Test func readOnlyConnectionRejectsWrites() throws {
        let path = NSTemporaryDirectory() + "ro-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let rw = try SQLiteDatabase(path: path)
        try rw.execute("CREATE TABLE t (id INTEGER)")
        let ro = try SQLiteDatabase(path: path, readOnly: true)
        #expect(throws: SQLiteError.self) { try ro.execute("INSERT INTO t VALUES (1)") }
        #expect(try ro.query("SELECT * FROM t").isEmpty)
    }

    @Test func fileDatabaseUsesWAL() throws {
        let path = NSTemporaryDirectory() + "wal-\(UUID().uuidString).sqlite"
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
        let db = try SQLiteDatabase(path: path)
        #expect(try db.query("PRAGMA journal_mode")[0].text("journal_mode") == "wal")
    }
}
