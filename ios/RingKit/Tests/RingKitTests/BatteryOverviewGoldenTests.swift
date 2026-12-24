// RingKitTests: the dashboard's battery section on databases the e2e golden cannot show: battery_log
// rows to the second (source "log-backfill": rows recovered from early logs, which reach a phone only
// inside a Mac backup), rows without a level, sync runs and stored "battery" samples.
// Golden/battery_overview.json is synthetic (tools/make_dashboard_golden.py): for each small database
// the rows as stored and what the Mac's build_dashboard.build_data shows for it. Each case is read
// twice: with its rows written straight into a phone database, and with its rows in a backup file
// that the phone imports. Levels, labels, the estimate, drain rates and nights must match value for
// value.
//
// One thing differs by choice. When the window holds no known level, the Mac's page goes on to the
// level of the latest sync run that went well; the phone says "unknown". The file holds both sides:
// battery_label and last_battery for the Mac's page, phone_label and phone_last_battery for the phone.
import Foundation
import XCTest
import RingKit
import RingScores
import RingStore
import RingTime

final class BatteryOverviewGoldenTests: XCTestCase {
    static let golden = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Golden").appendingPathComponent("battery_overview.json")

    private func loadCases() throws -> [GoldenJSON] {
        let g = try GoldenJSON.parse(try Data(contentsOf: Self.golden))
        XCTAssertTrue(g["about"].string?.hasPrefix("Synthetic data only") ?? false)
        return g["cases"].array
    }

    private func named(_ name: String, in cases: [GoldenJSON]) throws -> GoldenJSON {
        try XCTUnwrap(cases.first { $0["name"].string == name }, name)
    }

    /// The case's rows, written exactly as the Mac's database holds them: battery_log rows with their
    /// time as stored (to the minute or to the second) and their level or none, sync runs, samples.
    private func write(_ c: GoldenJSON, into db: RingDatabase) throws {
        let name = c["name"].string ?? "?"
        for row in c["battery_log"].array {
            let percent: SQLValue = row.array[1].int.map { SQLValue.integer(Int64($0)) } ?? SQLValue.null
            let charging: SQLValue = row.array[2].bool.map { SQLValue.integer($0 ? Int64(1) : Int64(0)) } ?? SQLValue.null
            let values: [SQLValue] = [SQLValue.text(row.array[0].string ?? ""), percent, charging,
                                      SQLValue.text(row.array[3].string ?? "")]
            try db.connection.execute("INSERT INTO battery_log (ts, percent, charging, source) VALUES (?,?,?,?)", values)
        }
        for run in c["sync_runs"].array {
            guard let at = WallMinute(iso: run.array[0].string ?? "") else {
                XCTFail("bad run time in \(name)")
                continue
            }
            try db.recordRun(ts: at, status: run.array[1].string ?? "", battery: run.array[2].int, notesJSON: "{}")
        }
        var points: [SeriesPoint] = []
        for s in c["samples"].array {
            guard let at = WallMinute(iso: s.array[0].string ?? ""), let v = s.array[1].double else {
                XCTFail("bad sample in \(name)")
                continue
            }
            points.append(SeriesPoint(ts: at, value: v))
        }
        try db.upsertSeries(kind: "battery", rows: points)
    }

    /// A phone that holds the case's rows, written straight into its database.
    private func phone(_ c: GoldenJSON) throws -> RingHistory {
        let history = try RingHistory.inMemory()
        try write(c, into: history.database)
        return history
    }

    /// A phone that imported a backup holding the case's rows. The backup file has the store's own
    /// schema, as the Mac's backup_db.sh copies ring.db. Every row must be added.
    private func phoneAfterImport(_ c: GoldenJSON, backup: String) throws -> RingHistory {
        let name = c["name"].string ?? "?"
        do {
            let mac = try RingDatabase(path: backup)
            try write(c, into: mac)
        }
        let history = try RingHistory.inMemory()
        let now = try XCTUnwrap(WallMinute(iso: c["now"].string ?? ""))
        let report = try history.importMacBackup(atPath: backup, now: now)
        XCTAssertFalse(report.alreadyImported, "\(name) | imported | rows")
        XCTAssertEqual(report.tables["battery_log"]?.added, c["battery_log"].array.count, "\(name) | imported | rows")
        XCTAssertEqual(report.tables["sync_runs"]?.added, c["sync_runs"].array.count, "\(name) | imported | rows")
        XCTAssertEqual(report.tables["samples"]?.added, c["samples"].array.count, "\(name) | imported | rows")
        return history
    }

    private func temporaryFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringkit-battery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The battery section of the case's page, as the phone reads it.
    private func overview(_ c: GoldenJSON, _ history: RingHistory) throws -> BatteryOverview {
        let today = try XCTUnwrap(RingDay(iso: c["today"].string ?? ""))
        let now = try XCTUnwrap(WallMinute(iso: c["now"].string ?? ""))
        let count = try XCTUnwrap(c["days_count"].int)
        return try history.batteryOverview(through: today, count: count, now: now)
    }

    private func same(_ e: GoldenJSON, _ v: Double?, _ ctx: String) {
        if e.isNull {
            XCTAssertNil(v, ctx)
        } else {
            XCTAssertEqual(e.double, v, ctx)
        }
    }

    /// Every value of one case against the phone's reading of `history`. `route` says how the rows got
    /// there; each message is "case | route | value".
    private func check(_ c: GoldenJSON, _ history: RingHistory, _ route: String) throws {
        let name = c["name"].string ?? "?"
        func ctx(_ field: String) -> String { "\(name) | \(route) | \(field)" }
        // No stored row is lost on the way to the scores.
        XCTAssertEqual(try history.batteryReadings().count, c["battery_log"].array.count, ctx("rows"))
        let b = try overview(c, history)

        XCTAssertEqual(c["battery"].array.map { $0.array[0].string ?? "" }, b.levels.map(\.time.iso), ctx("battery"))
        XCTAssertEqual(c["battery"].array.map { $0.array[1].double ?? .nan }, b.levels.map(\.percent), ctx("battery"))

        // The phone's label: the last known level in the window, and nothing else.
        XCTAssertEqual(c["phone_label"].string, b.label, ctx("phone_label"))
        if c["phone_last_battery"].isNull {
            XCTAssertNil(b.lastPercent, ctx("phone_last_battery"))
        } else {
            XCTAssertEqual(c["phone_last_battery"].int, b.lastPercent, ctx("phone_last_battery"))
        }
        // The Mac's page shows the same, unless its label came from the last sync run
        // (testALabelFromTheLastSyncRunIsTheMacsAlone).
        if c["label_from_last_sync"].bool != true {
            XCTAssertEqual(c["battery_label"].string, b.label, ctx("phone_label"))
        }

        let proj = c["battery_proj"]
        same(proj["rate_pct_per_h"], b.projection.ratePercentPerHour, ctx("battery_proj"))
        same(proj["hours_left"], b.projection.hoursLeft, ctx("battery_proj"))
        same(proj["days_left"], b.projection.daysLeft, ctx("battery_proj"))
        XCTAssertEqual(proj["warn"].bool, b.projection.warn, ctx("battery_proj"))

        // The Mac's page writes the midpoints to the minute; the phone keeps them to the second.
        XCTAssertEqual(c["battery_rates"].array.map { $0.array[0].string ?? "" },
                       b.drainRates.map(\.midpoint.minute.iso), ctx("battery_rates"))
        XCTAssertEqual(c["battery_rates"].array.map { $0.array[1].double ?? .nan },
                       b.drainRates.map(\.percentPerHour), ctx("battery_rates"))
        XCTAssertEqual(c["battery_rates_s"].array.map { $0.array[0].string ?? "" },
                       b.drainRates.map(\.midpoint.iso), ctx("battery_rates_s"))
        XCTAssertEqual(c["battery_rates_s"].array.map { $0.array[1].double ?? .nan },
                       b.drainRates.map(\.percentPerHour), ctx("battery_rates_s"))

        // The phone's Nights list: battery_stats.nights of the readings up to now, start in the window.
        let nights = c["nights"].array
        XCTAssertEqual(nights.count, b.nights.count, ctx("nights"))
        for (k, e) in nights.enumerated() where k < b.nights.count {
            let n = b.nights[k]
            XCTAssertEqual(e["day"].string, n.day.iso, ctx("nights"))
            XCTAssertEqual(e["start"].string, n.start.iso, ctx("nights"))
            XCTAssertEqual(e["start_pct"].int, n.startPercent, ctx("nights"))
            XCTAssertEqual(e["end"].string, n.end.iso, ctx("nights"))
            XCTAssertEqual(e["end_pct"].int, n.endPercent, ctx("nights"))
            same(e["rate"], n.percentPerHour, ctx("nights"))
            if e["reason"].isNull {
                XCTAssertNil(n.reason, ctx("nights"))
            } else {
                XCTAssertEqual(e["reason"].string, n.reason, ctx("nights"))
            }
        }
    }

    func testEveryCaseWithItsRowsStoredOnThePhone() throws {
        let cases = try loadCases()
        XCTAssertEqual(cases.count, 182)
        var toTheSecond = 0, withoutLevel = 0, recoveredWithoutLevel = 0
        var levels = 0, rates = 0, nights = 0, estimates = 0
        for c in cases {
            let history = try phone(c)
            try check(c, history, "stored")
            for row in c["battery_log"].array {
                let seconds = (row.array[0].string ?? "").utf8.count == 19
                if seconds { toTheSecond += 1 }
                if row.array[1].isNull { withoutLevel += 1 }
                if seconds, row.array[1].isNull, row.array[3].string == "log-backfill" { recoveredWithoutLevel += 1 }
            }
            let b = try overview(c, history)
            levels += b.levels.count
            rates += b.drainRates.count
            nights += b.nights.count
            if b.projection.ratePercentPerHour != nil { estimates += 1 }
        }
        // What the file holds: rows to the second, rows without a level, recovered rows that are both ...
        XCTAssertEqual(toTheSecond, 440)
        XCTAssertEqual(withoutLevel, 93)
        XCTAssertEqual(recoveredWithoutLevel, 72)
        // ... and what the phone made of them.
        XCTAssertEqual(levels, 408)
        XCTAssertEqual(rates, 101)
        XCTAssertEqual(nights, 41)
        XCTAssertEqual(estimates, 38)
    }

    /// The import route. The same rows lie in a backup of the Mac's database, rows to the second and
    /// rows without a level among them; the phone imports the file and then reads its battery section.
    func testEveryCaseWithItsRowsImportedFromAMacBackup() throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (k, c) in try loadCases().enumerated() {
            let history = try phoneAfterImport(c, backup: dir.appendingPathComponent("ring-\(k).db").path)
            try check(c, history, "imported")
        }
    }

    /// One battery reading of a sync, as the engine stores it.
    private func read(_ history: RingHistory, _ iso: String, _ percent: Int, ring: Int = 1) throws {
        let at = try XCTUnwrap(WallMinute(iso: iso))
        history.batteryRing = ring
        try history.syncSession(at: at) { try $0.recordBattery(percent: percent, charging: false, at: at) }
    }

    /// After a change of ring the card starts with the new ring: no level, estimate or night of the one before, also when
    /// both answered in one minute, and when a flight west puts the old ring's readings after the new one's.
    func testTheRingBeforeIsLeftOut() throws {
        let history = try RingHistory.inMemory()
        let now = WallMinute(iso: "2026-04-15T10:00")!
        func overview(ring: Int = 1) throws -> BatteryOverview {
            try history.batteryOverview(through: now.ringDay, now: now, ring: ring)
        }
        func assertEmpty(_ o: BatteryOverview, _ when: String) {
            XCTAssertNil(o.lastPercent, when)
            XCTAssertEqual(o.levels, [], when)
            XCTAssertEqual(o.drainRates, [], when)
            XCTAssertEqual(o.nights, [], when)
            XCTAssertEqual(o.projection, .unavailable, when)
        }
        // The older kind of reading, which only counts while there is no other, and never after a change of ring.
        try history.database.connection.execute("INSERT INTO samples (kind, ts, value) VALUES ('battery', '2026-04-14T07:00', 70)")
        XCTAssertEqual(try overview().levels.map(\.percent), [70])
        assertEmpty(try overview(ring: 2), "only the older kind")
        for (iso, percent) in [("2026-04-13T22:00", 40), ("2026-04-14T07:30", 30), ("2026-04-14T10:00", 18), ("2026-04-14T21:00", 15)] {
            try read(history, iso, percent)
        }
        XCTAssertEqual(try overview().nights.count, 1)
        XCTAssertTrue(try overview().projection.warn)
        assertEmpty(try overview(ring: .max), "chosen, not synced yet")
        assertEmpty(try overview(ring: 2), "the first sync read no level")

        try read(history, "2026-04-14T10:00", 90, ring: 2)
        try read(history, "2026-04-14T14:00", 86, ring: 2)
        for ring in [1, 2] {    // also when only the stored readings say that the ring was changed
            let after = try overview(ring: ring)
            XCTAssertEqual(after.levels.map(\.percent), [90, 86])
            XCTAssertEqual(after.lastPercent, 86)
            XCTAssertEqual(after.drainRates.map(\.percentPerHour), [1])
            XCTAssertEqual(after.nights, [])
            XCTAssertFalse(after.projection.warn)
        }
        // A night of the new ring counts again.
        try read(history, "2026-04-14T22:00", 80, ring: 2)
        try read(history, "2026-04-15T07:00", 71, ring: 2)
        XCTAssertEqual(try overview(ring: 2).nights.map(\.startPercent), [80])

        // Back to the first ring, in the same minute once more: it starts again, and no reading took another's place.
        assertEmpty(try overview(ring: 3), "changed again")
        try read(history, "2026-04-14T10:00", 55, ring: 3)
        XCTAssertEqual(try overview(ring: 3).levels.map(\.percent), [55])
        XCTAssertEqual(try history.database.latestBatteryRing(), 3)
        let stored = try history.database.batteryHistory()
        XCTAssertEqual(stored.count, 9)
        XCTAssertEqual(stored.filter { $0.ts == "2026-04-14T10:00" }.map { "\($0.percent ?? -1) \($0.source)" },
                       ["18 sync", "90 sync.ring2", "55 sync.ring3"])
    }

    func testTheRingsNumberInTheSource() {
        for (source, ring) in [("sync", 1), ("sync.ring2", 2), ("sync-start.ring12", 12), ("sync.ring1", 1), ("sync.ring", 1),
                               ("sync.ring-2", 1), ("sync.ringx", 1), ("", 1)] {
            XCTAssertEqual(RingDatabase.batteryRing(of: source), ring, source)
        }
        for ring in 1...12 {
            XCTAssertEqual(RingDatabase.batteryRing(of: RingDatabase.batterySource("sync", ring: ring)), ring)
        }
    }

    /// Backups from before and after a change of ring, restored in any order, on the same phone or a new one: every
    /// reading is there once, each ring's apart, also when both answered in one minute, with the same level or another.
    func testARestoreKeepsTheRingsApart() throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = WallMinute(iso: "2026-04-14T20:00")!
        for second in [20, 90] {
            let phone = try RingHistory(path: dir.appendingPathComponent("phone-\(second).db").path)
            func backup(_ name: String) throws -> String {
                let path = dir.appendingPathComponent("\(name)-\(second).db").path
                try phone.database.connection.execute("VACUUM INTO ?", [.text(path)])
                return path
            }
            try read(phone, "2026-04-14T08:00", 25)
            try read(phone, "2026-04-14T10:00", 20)
            let first = try backup("first")
            try read(phone, "2026-04-14T10:00", second, ring: 2)
            try read(phone, "2026-04-14T12:00", 88, ring: 2)
            let middle = try backup("middle")
            try read(phone, "2026-04-14T10:00", 60, ring: 3)
            let last = try backup("last")
            let stored = try phone.database.batteryHistory()
            XCTAssertEqual(stored.count, 5)

            for order in [[last, middle, first], [first, middle, last], [first, last, middle], [middle, last, first], [last, first, last]] {
                for target in [try RingHistory.inMemory(), phone] {
                    for path in order {
                        let report = try target.importMacBackup(atPath: path, now: now)
                        if !report.alreadyImported { XCTAssertEqual(report.tables["battery_log"]?.conflicts, 0) }
                    }
                    XCTAssertEqual(try target.database.batteryHistory(), stored)
                    XCTAssertEqual(try target.batteryOverview(through: now.ringDay, now: now).levels.map(\.percent), [60])
                }
            }
        }
    }

    /// The import route for one row, stated by hand: a recovered row to the second without a level.
    /// With it the latest reading has no level, so the phone does not say "Charge soon" though the last
    /// known level is 20%; without it (the next case of the file) the phone does.
    func testARecoveredRowWithoutALevelComesThroughTheImport() throws {
        let cases = try loadCases()
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }

        let withRow = try named("a low level, then an unknown level to the second: no warning", in: cases)
        let history = try phoneAfterImport(withRow, backup: dir.appendingPathComponent("ring-with.db").path)
        XCTAssertEqual(try history.database.batteryHistory(), [
            RingStore.BatteryReading(ts: "2026-04-14T08:00", percent: 20, charging: false, source: "sync-start"),
            RingStore.BatteryReading(ts: "2026-04-14T10:00:30", percent: nil, charging: false, source: "log-backfill"),
        ])
        XCTAssertEqual(try history.batteryReadings().map(\.second.iso), ["2026-04-14T08:00:00", "2026-04-14T10:00:30"])
        let b = try overview(withRow, history)
        let eight = try XCTUnwrap(WallMinute(iso: "2026-04-14T08:00"))
        XCTAssertEqual(b.label, "20%")
        XCTAssertEqual(b.lastPercent, 20)
        XCTAssertEqual(b.levels, [BatteryLevel(time: eight, percent: 20)])
        XCTAssertFalse(b.projection.warn)

        let withoutRow = try named("the same low level without the later row: Charge soon", in: cases)
        let other = try phoneAfterImport(withoutRow, backup: dir.appendingPathComponent("ring-without.db").path)
        let plain = try overview(withoutRow, other)
        XCTAssertEqual(plain.label, "20%")
        XCTAssertTrue(plain.projection.warn)
    }

    /// The one place where the two pages differ by choice, both sides stated here. The window holds no
    /// known level and a sync run went well at or before "now": the Mac's page
    /// (build_dashboard.build_data, read from the golden file) shows that run's level; the phone has no
    /// such step and says "unknown", with no last level.
    func testALabelFromTheLastSyncRunIsTheMacsAlone() throws {
        let cases = try loadCases()
        let stated: [(name: String, macLabel: String, macLevel: Int)] = [
            ("no battery log, an ok sync run at 62%", "62%", 62),
            ("only an unknown level to the second in the window, an ok sync run at 58%", "58%", 58),
            ("known levels only before the window, the last of them 41%, an ok sync run at 47%", "47%", 47),
            ("only a reading 30 s into now's minute, an ok sync run at 62%", "62%", 62),
            ("a failed run after the ok run: the ok run's level", "62%", 62),
            ("a failed run with a level after the ok run: still the ok run's level", "62%", 62),
            ("an ok sync run in now's minute is used", "59%", 59),
            ("an ok sync run a minute after now is not used", "62%", 62),
            ("an ok sync run at 4%: very low on the Mac's page", "very low", 4),
            ("an ok sync run at 0%", "very low", 0),
            ("stored samples and an ok sync run: the chart from the samples, the label from the run", "62%", 62),
        ]
        for s in stated {
            let c = try named(s.name, in: cases)
            // the Mac's page
            XCTAssertEqual(c["battery_label"].string, s.macLabel, s.name)
            XCTAssertEqual(c["last_battery"].int, s.macLevel, s.name)
            // the phone
            let b = try overview(c, phone(c))
            XCTAssertEqual(b.label, "unknown", s.name)
            XCTAssertNil(b.lastPercent, s.name)
        }
        // Every case of that kind in the file, and every case where both pages say the same.
        var fromLastSync = 0, sameOnBoth = 0
        for c in cases {
            let name = c["name"].string ?? "?"
            let b = try overview(c, phone(c))
            if c["label_from_last_sync"].bool == true {
                XCTAssertNotEqual(c["battery_label"].string, "unknown", name)
                XCTAssertFalse(c["last_battery"].isNull, name)
                XCTAssertEqual(b.label, "unknown", name)
                XCTAssertNil(b.lastPercent, name)
                fromLastSync += 1
            } else {
                XCTAssertEqual(c["battery_label"].string, b.label, name)
                if c["last_battery"].isNull {
                    XCTAssertNil(b.lastPercent, name)
                } else {
                    XCTAssertEqual(c["last_battery"].int, b.lastPercent, name)
                }
                sameOnBoth += 1
            }
        }
        XCTAssertEqual(fromLastSync, 26)
        XCTAssertEqual(sameOnBoth, 156)
    }
}
