// RingStoreTests: golden (f), the schema. RingStore must leave the same sqlite_master rows as store.py's
// connect(), for a new database and for one with the oldest table shapes.
// Golden: Tests/Golden/store_schema.json, written by tools/make_schema_golden.py (synthetic only).
import Foundation
import XCTest
@testable import RingStore
@testable import RingTestSupport

final class SchemaGoldenTests: XCTestCase {
    private func master(_ db: SQLiteConnection) throws -> JSON {
        Golden.rows(try db.query("SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name"))
    }

    private func tempPath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ringstore-\(UUID().uuidString).db").path
    }

    func testSchemaTextIsStorePys() throws {
        let golden = try Golden.load("store_schema.json")
        let python = try XCTUnwrap(golden["schema_script"].string)
        XCTAssertEqual(RingSchema.script.text, String(python.dropFirst().dropLast()))
        XCTAssertEqual(python.first, "\n")
        XCTAssertEqual(python.last, "\n")
    }

    func testFreshDatabaseMatchesGolden() throws {
        let golden = try Golden.load("store_schema.json")
        let store = try RingDatabase.inMemory()
        XCTAssertEqual(try master(store.connection), golden["fresh"])
    }

    func testFreshFileDatabaseMatchesGoldenAndReopens() throws {
        let golden = try Golden.load("store_schema.json")
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        do {
            let store = try RingDatabase(path: path)
            XCTAssertEqual(try master(store.connection), golden["fresh"])
        }
        let again = try RingDatabase(path: path)          // migrations are idempotent
        XCTAssertEqual(try master(again.connection), golden["fresh"])
        XCTAssertTrue(try again.integrityOK())
    }

    func testLegacyDatabaseMigratesLikeStorePy() throws {
        let golden = try Golden.load("store_schema.json")
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        do {
            let old = try SQLiteConnection(path: path)
            try old.executeScript(SQL(trusted: try XCTUnwrap(golden["legacy_ddl"].string)))
        }
        let store = try RingDatabase(path: path)
        XCTAssertEqual(try master(store.connection), golden["legacy"])
        for item in golden["legacy_queries"].array {
            let name = try XCTUnwrap(item[0].string)
            let sql = SQL(trusted: try XCTUnwrap(item[1].string))
            XCTAssertEqual(Golden.rows(try store.connection.query(sql)), golden["legacy_data"][name], name)
        }
        let reopened = try RingDatabase(path: path)
        XCTAssertEqual(try master(reopened.connection), golden["legacy"])
    }

    func testNoDeletesCreatesStorePysTempTriggers() throws {
        let golden = try Golden.load("store_schema.json")
        let store = try RingDatabase.inMemory()
        let temp = try store.withNoDeletes {
            Golden.rows(try store.connection.query(
                "SELECT type, name, tbl_name, sql FROM sqlite_temp_master ORDER BY type, name")).array
        }
        let expected = golden["no_deletes_temp"].array
        XCTAssertEqual(expected.count, 2)
        for row in expected {
            XCTAssertTrue(temp.contains(row), "missing \(row)")
        }
        // RingStore adds one more: raw_packets may not be updated either.
        XCTAssertEqual(temp.count, expected.count + 1)
        XCTAssertTrue(try store.connection.query("SELECT name FROM sqlite_temp_master").isEmpty)
        // The main schema is unchanged by the guard.
        XCTAssertEqual(try master(store.connection), golden["fresh"])
    }

    func testBusyTimeoutIsThirtySeconds() throws {
        let store = try RingDatabase.inMemory()
        XCTAssertEqual(try store.connection.scalar("PRAGMA busy_timeout")?.int, 30_000)
    }

    func testSQLiteIsLinked() {
        XCTAssertEqual(RingStoreModule.sqliteVersion.split(separator: ".").first, "3")
    }
}
