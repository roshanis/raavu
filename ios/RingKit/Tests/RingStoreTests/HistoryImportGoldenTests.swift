// RingStoreTests: the history import against its golden file. The backups are synthetic (store.py and
// demo_data.py, seed 7) and the expected results come from tools/make_import_golden.py's reference
// import. Golden: Tests/Golden/import_history.json.
import Foundation
import XCTest
import RingTime
@testable import RingStore
@testable import RingTestSupport

/// Builds synthetic SQLite files and folders for the import tests.
enum ImportFixtures {
    static func tempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringstore-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A golden value as the SQLite value store.py stored: integers in INTEGER columns stay integers,
    /// and {"blob": "aa bb"} objects restore binary BLOBs.
    static func value(_ json: JSON, type: String) -> SQLValue {
        switch json {
        case .string(let s): return .text(s)
        case .number(let d):
            if type.uppercased().contains("INT"), let i = Int64(exactly: d) { return .integer(i) }
            return .real(d)
        case .bool(let b): return .integer(b ? 1 : 0)
        case .object(let o):
            if let hx = o["blob"]?.string, let bytes = PacketHex.decode(hx) { return .blob(bytes) }
            return .null
        default: return .null
        }
    }

    /// Inserts golden rows ({"name", "columns": [[name, type]], "rows"}) into `db`.
    static func insert(_ table: JSON, into db: SQLiteConnection) throws {
        let name = try XCTUnwrap(table["name"].string)
        let columns = table["columns"].array.map { (name: $0[0].string ?? "", type: $0[1].string ?? "") }
        let sql = SQL(trusted: "INSERT INTO \(name) (\(columns.map(\.name).joined(separator: ", "))) VALUES ("
                      + Array(repeating: "?", count: columns.count).joined(separator: ",") + ")")
        for row in table["rows"].array {
            try db.execute(sql, zip(row.array, columns).map { value($0, type: $1.type) })
        }
    }

    /// Writes the golden source `name` (DDL and rows, or a base source plus extra rows) to `path`.
    static func writeSource(_ name: String, golden: JSON, to path: String) throws {
        let source = golden["sources"][name]
        let db = try SQLiteConnection(path: path)
        if let base = source["from"].string {
            let full = golden["sources"][base]
            for ddl in full["ddl"].array { try db.executeScript(SQL(trusted: try XCTUnwrap(ddl.string))) }
            for table in full["tables"].array { try insert(table, into: db) }
            for table in source["extra"].array { try insert(table, into: db) }
        } else {
            for ddl in source["ddl"].array { try db.executeScript(SQL(trusted: try XCTUnwrap(ddl.string))) }
            for table in source["tables"].array { try insert(table, into: db) }
        }
        let version = try XCTUnwrap(source["user_version"].int)
        try db.execute(SQL(trusted: "PRAGMA user_version = \(version)"))
    }

    static func bytes(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }

    static func listing(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }
}

final class HistoryImportGoldenTests: XCTestCase {
    private var golden: JSON!
    private var dir: URL!

    override func setUpWithError() throws {
        golden = try Golden.load("import_history.json")
        dir = try ImportFixtures.tempDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testLedgerTableIsTheGoldensAndPhoneOnly() throws {
        XCTAssertEqual(RingSchema.phoneImportsTable.text, golden["phone_imports_ddl"].string)
        XCTAssertEqual(HistoryImport.kind, golden["import_kind"].string)
        // A new phone database still has store.py's schema exactly: the ledger appears with the first import.
        let store = try RingDatabase.inMemory()
        XCTAssertEqual(try store.connection.scalar("SELECT COUNT(*) FROM sqlite_master WHERE name='phone_imports'")?.int, 0)
        XCTAssertEqual(try store.historyImports(), [])
    }

    func testTablesAndColumnsAreTheGoldens() {
        XCTAssertEqual(HistoryImport.tables, golden["tables"].array.compactMap(\.string))
        for (table, columns) in HistoryImport.requiredTables {
            XCTAssertEqual(columns, golden["required"][table].array.compactMap(\.string), table)
        }
        for (table, columns) in HistoryImport.optionalTables {
            XCTAssertEqual(columns, golden["optional"][table].array.compactMap(\.string), table)
        }
        XCTAssertEqual(HistoryImport.requiredTables.count, golden["required"].object.count)
        XCTAssertEqual(HistoryImport.optionalTables.count, golden["optional"].object.count)
    }

    func testSHA256MatchesHashlib() throws {
        let vectors = golden["sha256_vectors"].array
        XCTAssertGreaterThan(vectors.count, 5)
        for v in vectors {
            let input = try XCTUnwrap(PacketHex.decode(try XCTUnwrap(v[0].string)))
            XCTAssertEqual(RingSHA256.hex(input), v[1].string, "\(input.count) bytes")
            // Fed in uneven pieces, the digest is the same.
            var sha = RingSHA256()
            var i = 0, step = 1
            while i < input.count {
                let end = min(input.count, i + step)
                sha.update(input[i..<end])
                i = end
                step = step * 3 % 97 + 1
            }
            XCTAssertEqual(PacketHex.encode(sha.finalize()).replacingOccurrences(of: " ", with: ""), v[1].string)
        }
        // FIPS 180-4's one-million-"a" example.
        XCTAssertEqual(RingSHA256.hex([UInt8](repeating: 0x61, count: 1_000_000)),
                       "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testScenarios() throws {
        let scenarios = golden["scenarios"].array
        XCTAssertEqual(scenarios.count, 6)
        for (n, scenario) in scenarios.enumerated() {
            try runScenario(scenario, number: n)
        }
    }

    private func runScenario(_ scenario: JSON, number: Int) throws {
        let name = try XCTUnwrap(scenario["name"].string)
        let phonePath = dir.appendingPathComponent("phone-\(number).db").path
        let store = try RingDatabase(path: phonePath)
        for table in scenario["phone_before"].array {
            try ImportFixtures.insert(table, into: store.connection)
        }

        var built: [String: String] = [:]
        var lastAfter: [String: JSON] = [:]
        for (i, step) in scenario["imports"].array.enumerated() {
            let source = try XCTUnwrap(step["source"].string)
            let context = "\(name), import \(i + 1) (\(source))"
            let path: String
            if let done = built[source] {
                path = done
            } else {
                let folder = dir.appendingPathComponent("Colmi Ring Backups \(number) \(source)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                path = folder.appendingPathComponent(try XCTUnwrap(golden["sources"][source]["file_name"].string)).path
                try ImportFixtures.writeSource(source, golden: golden, to: path)
                built[source] = path
            }
            let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
            let bytesBefore = try ImportFixtures.bytes(path)
            let filesBefore = try ImportFixtures.listing(folder)
            let modifiedBefore = try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date

            let now = try XCTUnwrap(WallMinute(iso: try XCTUnwrap(step["now"].string)))
            let report = try store.importHistory(fromBackupAt: path, now: now)

            // The backup is never changed, and SQLite left nothing next to it.
            XCTAssertEqual(try ImportFixtures.bytes(path), bytesBefore, context)
            XCTAssertEqual(try ImportFixtures.listing(folder), filesBefore, context)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date,
                           modifiedBefore, context)

            XCTAssertEqual(report.alreadyImported, step["already_imported"].bool, context)
            XCTAssertEqual(report.sourceName, golden["sources"][source]["file_name"].string, context)
            XCTAssertEqual(report.sha256, try RingSHA256.hex(fileAtPath: path), context)
            XCTAssertEqual(report.missingTables, step["missing_tables"].array.compactMap(\.string), context)
            var expected: [String: ImportCounts] = [:]
            for (table, c) in step["counts"].object {
                expected[table] = ImportCounts(source: c["source"].int ?? -1, added: c["added"].int ?? -1,
                                               present: c["present"].int ?? -1, conflicts: c["conflicts"].int ?? -1,
                                               skipped: c["skipped"].int ?? -1)
            }
            XCTAssertEqual(report.tables, expected, context)
            for (table, c) in report.tables {
                XCTAssertEqual(c.source, c.added + c.present + c.conflicts + c.skipped, "\(context): \(table)")
            }

            var after: [String: JSON] = [:]
            for query in golden["phone_queries"].array {
                let table = try XCTUnwrap(query[0].string)
                after[table] = Golden.rows(try store.connection.query(SQL(trusted: try XCTUnwrap(query[1].string))))
            }
            for (table, count) in step["row_counts"].object {
                XCTAssertEqual(after[table]?.array.count, count.int, "\(context): \(table)")
            }
            XCTAssertEqual(after["phone_imports"], step["ledger"], context)
            if report.alreadyImported {
                XCTAssertEqual(after, lastAfter, "\(context): an import of the same file changed nothing")
            }
            lastAfter = after

            // The ledger's key is the file's SHA-256.
            let records = try store.historyImports()
            XCTAssertEqual(records.count, step["ledger"].array.count, context)
            XCTAssertTrue(records.contains { $0.sha256 == report.sha256 && $0.sourceName == report.sourceName }, context)
            XCTAssertTrue(try store.integrityOK(), context)
            XCTAssertFalse(store.deletesBlocked, context)

            if !step["phone_after"].isNull {
                for (table, rows) in step["phone_after"].object {
                    XCTAssertEqual(after[table], rows, "\(context): \(table)")
                }
            }
        }
    }
}
