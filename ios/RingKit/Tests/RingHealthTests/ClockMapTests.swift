// RingHealthTests: the map from the ring's wall clock to real moments. Every case of the clock map's rules:
// a normal day, both clock changes with the morning set, travel west and east, a night across a set with
// a new offset, the zone rules before the log, the 120-second night edges, and how candidates are counted.
// Source of truth: RingClockMap's documented rules (ClockMap.swift). Synthetic logs and zones only.
import XCTest
import RingHealth
import RingTime

final class ClockMapTests: XCTestCase {
    private func slot(_ map: RingClockMap, _ wall: String) -> Placement {
        map.placeSlot(start: H.m(wall), minutes: 15)
    }

    private func night(_ map: RingClockMap, _ start: String, _ end: String) -> Placement {
        map.placeNight(start: H.m(start), end: H.m(end))
    }

    /// Real starts of the slots, read with `offset`, are 900 seconds apart: no gap and no jump.
    private func assertContinuous(_ walls: [WallMinute], _ map: RingClockMap, _ offset: Int,
                                  file: StaticString = #filePath, line: UInt = #line) {
        var last: Int64?
        for w in walls {
            XCTAssertEqual(map.placeSlot(start: w, minutes: 15), .placed(offset: offset), w.iso, file: file, line: line)
            let real = w.timegm - Int64(offset)
            if let last { XCTAssertEqual(real - last, 900, w.iso, file: file, line: line) }
            last = real
        }
    }

    func testNormalDayUsesLastSet() {
        let map = RingClockMap(sets: [H.set("2026-11-16T07:42:10", -21600)], zone: H.central)
        XCTAssertEqual(slot(map, "2026-11-16T23:00"), .placed(offset: -21600))
        XCTAssertEqual(H.m("2026-11-16T23:00").timegm + 21600, H.m("2026-11-17T05:00").timegm)
        XCTAssertEqual(night(map, "2026-11-16T23:00", "2026-11-17T07:00"), .placed(offset: -21600))
        // Same-offset sets merge: a hand sync at 03:00:30 inside the night and the next morning's set
        // change nothing, so the night and the slot holding the 03:00:30 set are placed.
        let merged = RingClockMap(sets: [H.set("2026-11-16T07:42:10", -21600), H.set("2026-11-17T03:00:30", -21600),
                                         H.set("2026-11-17T07:41:00", -21600)], zone: H.central)
        XCTAssertEqual(merged.entries, [H.set("2026-11-16T07:42:10", -21600)])
        XCTAssertEqual(night(merged, "2026-11-16T23:00", "2026-11-17T07:00"), .placed(offset: -21600))
        XCTAssertEqual(slot(merged, "2026-11-17T03:00"), .placed(offset: -21600))
    }

    /// Issue 191 (Codex on PR 192): at 10:00 destination time a clock set from UTC-6 to UTC-5 goes out and the link
    /// drops before the answer; a retry at 13:00 is confirmed. In between the ring kept either offset, so a
    /// slot at 11:00 was at 17:00 UTC (not taken) or at 16:00 UTC (taken): it is left out, not sent an hour off.
    func testASetTheRingMayHaveTakenLeavesTheTimeUntilTheNextOneOut() {
        let before = H.set("2026-11-16T07:40:00", -21600), maybe = H.set("2026-11-16T10:00:00", -18000)
        let log = [before.text, ClockSetLog.unsureText(maybe)]
        XCTAssertEqual(ClockSetLog.parse(log), [before], "not a set the ring took")
        XCTAssertEqual(ClockSetLog.parseUnsure(log), [maybe])
        let open = RingClockMap(sets: [before], unsure: [maybe], zone: H.central)
        let taken = RingClockMap(sets: [before, H.set("2026-11-16T13:00:00", -18000)], unsure: [maybe], zone: H.central)
        let back = RingClockMap(sets: [before, H.set("2026-11-16T13:00:00", -21600)], unsure: [maybe], zone: H.central)
        for map in [open, taken, back] {
            XCTAssertEqual(slot(map, "2026-11-16T08:45"), .placed(offset: -21600), "before the write")
            XCTAssertEqual(slot(map, "2026-11-16T09:15"), .placed(offset: -21600), "after it, only the old clock shows this")
            XCTAssertEqual(slot(map, "2026-11-16T11:00"), .ambiguous)
            XCTAssertEqual(night(map, "2026-11-16T10:15", "2026-11-16T11:30"), .ambiguous)
            XCTAssertEqual(night(map, "2026-11-15T23:00", "2026-11-16T07:00"), .placed(offset: -21600))
            // A sleep that began before the write: its end is an hour off if the ring took it.
            XCTAssertEqual(night(map, "2026-11-16T08:00", "2026-11-16T11:30"), .ambiguous)
        }
        XCTAssertEqual(slot(open, "2026-11-16T20:00"), .ambiguous, "no answer yet")
        XCTAssertEqual(slot(taken, "2026-11-16T13:15"), .placed(offset: -18000))
        XCTAssertEqual(slot(back, "2026-11-16T14:00"), .placed(offset: -21600))
        // The offset the ring had anyway: nothing is unclear.
        let same = RingClockMap(sets: [before], unsure: [H.set("2026-11-16T10:00:00", -21600)], zone: H.central)
        XCTAssertEqual(slot(same, "2026-11-16T11:00"), .placed(offset: -21600))
        XCTAssertEqual(night(same, "2026-11-16T08:00", "2026-11-16T11:30"), .placed(offset: -21600))
        // The retry known, a slot the first look wrongly placed (without the mark) is an hour late.
        let unmarked = RingClockMap(sets: [before, H.set("2026-11-16T13:00:00", -18000)], zone: H.central)
        XCTAssertEqual(slot(unmarked, "2026-11-16T11:00"), .placed(offset: -21600), "what the mark prevents")
    }

    /// The same with the retry in the middle of a night: the ring at UTC-5, a set at 20:00 UTC-7 never answered, and
    /// one it took at 06:30. A night from 23:00 to 07:00 is all on the old clock (it ended at 05:00 UTC-7), or on
    /// the new one, which the retry only went on with. So it is left out, not sent two hours off.
    func testANightAcrossTheRetryOfASetTheRingMayHaveTaken() {
        let old = H.set("2026-11-15T07:40:00", -18000), maybe = H.set("2026-11-16T20:00:00", -25200)
        let map = RingClockMap(sets: [old, H.set("2026-11-17T06:30:00", -25200)], unsure: [maybe], zone: H.central)
        XCTAssertEqual(night(map, "2026-11-16T23:00", "2026-11-17T07:00"), .ambiguous)
        XCTAssertEqual(night(map, "2026-11-17T23:00", "2026-11-18T07:00"), .placed(offset: -25200), "the next one")
        // A later set in another zone ends it: the night after that one has only its zone.
        let on = RingClockMap(sets: [old, H.set("2026-11-17T06:30:00", -25200), H.set("2026-11-17T12:00:00", -18000)],
                              unsure: [maybe], zone: H.central)
        XCTAssertEqual(night(on, "2026-11-16T23:00", "2026-11-17T07:00"), .ambiguous)
        XCTAssertEqual(night(on, "2026-11-17T23:00", "2026-11-18T07:00"), .placed(offset: -18000))
        // The retry back in the old zone: the night runs past it only on the new clock, which it ended.
        let back = RingClockMap(sets: [old, H.set("2026-11-17T08:30:00", -18000)], unsure: [maybe], zone: H.central)
        XCTAssertEqual(night(back, "2026-11-16T23:00", "2026-11-17T07:00"), .placed(offset: -18000))
    }

    func testSpringForwardNightAndMorningSet() {
        // The zone moves to -18000 at 02:00; the ring keeps -21600 until the set at 07:35 new time
        // (06:35 on the ring's old clock), which comes after the night was pulled.
        let map = RingClockMap(sets: [H.set("2026-03-07T07:40:00", -21600), H.set("2026-03-08T07:35:00", -18000)],
                               zone: H.central)
        XCTAssertEqual(night(map, "2026-03-07T23:00", "2026-03-08T06:30"), .placed(offset: -21600))
        // The slot holding the set moment on the new clock uses the new offset.
        XCTAssertEqual(slot(map, "2026-03-08T07:30"), .placed(offset: -18000))
        // The old clock ran on through 02:00 to 03:00, so every old-clock slot up to the set is placed with the
        // old offset, 900 seconds apart: nothing lands in the missing hour and nothing is left out.
        assertContinuous(H.slots(from: "2026-03-07T22:00", through: "2026-03-08T06:30"), map, -21600)
        // After the set, the new offset, also continuous.
        assertContinuous(H.slots(from: "2026-03-08T07:30", through: "2026-03-08T12:00"), map, -18000)
    }

    func testFallBackNightWithMorningSetInsideNightRange() {
        // The zone moves back to -21600 at 02:00; the set at 07:35 new time found the ring at 08:35.
        let map = RingClockMap(sets: [H.set("2026-10-31T07:40:00", -18000), H.set("2026-11-01T07:35:00", -21600)],
                               zone: H.central)
        let start = "2026-10-31T23:00"
        let end = "2026-11-01T08:30"
        XCTAssertEqual(night(map, start, end), .placed(offset: -18000))
        // Placed whole with one offset: the real in-bed span equals the ring's span, no gap, not stretched.
        let bed = HealthMapping.sleepSamples(H.night(start, end, [("light", 570)]), wakeDay: H.day("2026-11-01"),
                                             map: map, now: H.unix("2026-11-02T12:00", 0), zone: H.central).samples[0]
        XCTAssertEqual(bed.sleep, .inBed)
        XCTAssertEqual(bed.start, H.unix(start, -18000))
        XCTAssertEqual(bed.end - bed.start, 9 * 3600 + 1800)
        for w in ["07:30", "07:45", "08:00", "08:15", "08:30"] {
            XCTAssertEqual(slot(map, "2026-11-01T" + w), .ambiguous, w)
        }
        XCTAssertEqual(slot(map, "2026-11-01T08:45"), .placed(offset: -21600))
        XCTAssertEqual(slot(map, "2026-11-01T07:15"), .placed(offset: -18000))
        // The zone's repeated hour does not matter: the ring stayed on -18000 until the set.
        assertContinuous(H.slots(from: "2026-10-31T22:00", through: "2026-11-01T07:15"), map, -18000)
    }

    func testWestwardTripNight() {
        // Home -21600; a set at 14:00 new time (-43200) moved the ring back from 20:00 home time.
        let zone = H.fixed(-21600)
        let map = RingClockMap(sets: [H.set("2026-06-09T07:40:00", -21600), H.set("2026-06-10T14:00:00", -43200)],
                               zone: zone)
        XCTAssertEqual(night(map, "2026-06-09T23:00", "2026-06-10T07:00"), .placed(offset: -21600))
        // The six repeated hours on the ring: every slot from 14:00 to 19:45 is skipped.
        let repeated = H.slots(from: "2026-06-10T14:00", through: "2026-06-10T19:45")
        XCTAssertEqual(repeated.count, 24)
        for w in repeated { XCTAssertEqual(map.placeSlot(start: w, minutes: 15), .ambiguous, w.iso) }
        // The slots on either side touch the set moment exactly and are not counted for the other side.
        XCTAssertEqual(slot(map, "2026-06-10T13:45"), .placed(offset: -21600))
        XCTAssertEqual(slot(map, "2026-06-10T20:00"), .placed(offset: -43200))
        XCTAssertEqual(night(map, "2026-06-10T22:00", "2026-06-11T06:00"), .placed(offset: -43200))
    }

    func testEastwardTrip() {
        // Home -21600; a set at 09:00:20 new time (+3600) moved the ring forward from 02:00:20 home time.
        let map = RingClockMap(sets: [H.set("2026-06-09T07:40:00", -21600), H.set("2026-06-10T09:00:20", 3600)],
                               zone: H.fixed(-21600))
        // Every slot the ring's clock showed is placed: home time up to the set, the new time after it.
        for w in H.slots(from: "2026-06-09T22:00", through: "2026-06-10T02:00") {
            XCTAssertEqual(map.placeSlot(start: w, minutes: 15), .placed(offset: -21600), w.iso)
        }
        for w in H.slots(from: "2026-06-10T09:00", through: "2026-06-10T23:45") {
            XCTAssertEqual(map.placeSlot(start: w, minutes: 15), .placed(offset: 3600), w.iso)
        }
        // Wall times the ring skipped over fit no segment.
        for w in H.slots(from: "2026-06-10T02:15", through: "2026-06-10T08:45") {
            XCTAssertEqual(map.placeSlot(start: w, minutes: 15), .outside, w.iso)
        }
        XCTAssertEqual(night(map, "2026-06-09T23:00", "2026-06-10T01:30"), .placed(offset: -21600))
        XCTAssertEqual(night(map, "2026-06-10T23:00", "2026-06-11T07:00"), .placed(offset: 3600))
    }

    func testNightStraddlingOffsetChangeIsSkipped() {
        // A hand sync at 03:00 new time on the night the clocks go forward: the ring read 02:00.
        let map = RingClockMap(sets: [H.set("2026-03-07T07:40:00", -21600), H.set("2026-03-08T03:00:00", -18000)],
                               zone: H.central)
        XCTAssertEqual(night(map, "2026-03-07T23:00", "2026-03-08T07:00"), .outside)
        let wanted = HealthMapping.sleepSamples(H.night("2026-03-07T23:00", "2026-03-08T07:00", [("light", 480)]),
                                                wakeDay: H.day("2026-03-08"), map: map,
                                                now: H.unix("2026-03-09T12:00", 0), zone: H.central)
        XCTAssertEqual(wanted.samples, [])
        XCTAssertEqual(wanted.skippedGroups, [HealthGroup(kind: .sleep, day: H.day("2026-03-08"))])
        XCTAssertEqual(wanted.skippedNights, 1)
        XCTAssertEqual(wanted.clockSkips, 1)
    }

    func testPreLogZoneRules() {
        let map = RingClockMap(sets: [], zone: H.central)
        // The repeated hour: the earlier moment (the larger offset).
        XCTAssertEqual(map.zoneOffset(at: H.m("2026-11-01T01:30")), -18000)
        XCTAssertEqual(map.zoneOffset(at: H.m("2026-11-01T01:00")), -18000)
        // The missing hour: the offset from a day before.
        XCTAssertEqual(map.zoneOffset(at: H.m("2026-03-08T02:30")), -21600)
        XCTAssertEqual(map.zoneOffset(at: H.m("2026-03-08T02:00")), -21600)
        // Outside the changes.
        XCTAssertEqual(map.zoneOffset(at: H.m("2026-03-08T01:45")), -21600)
        XCTAssertEqual(map.zoneOffset(at: H.m("2026-03-08T03:00")), -18000)
        XCTAssertEqual(map.zoneOffset(at: H.m("2026-11-01T02:00")), -21600)
        XCTAssertEqual(map.zoneOffset(at: H.m("2026-07-01T12:00")), -18000)
        XCTAssertEqual(slot(map, "2026-11-01T01:30"), .placed(offset: -18000))
        XCTAssertEqual(slot(map, "2026-03-08T03:00"), .placed(offset: -18000))
        // A slot takes the offset at its start: the last slot before each change.
        XCTAssertEqual(slot(map, "2026-03-08T02:45"), .placed(offset: -21600))
        XCTAssertEqual(slot(map, "2026-11-01T01:45"), .placed(offset: -18000))
        // East of Greenwich the missing hour also takes the offset from a day before, not from an hour before.
        let east = RingClockMap(sets: [], zone: FixedRulesZone(identifier: "Test/East", steps: [
            (fromUnix: 0, offset: 3600), (fromUnix: H.unix("2026-03-29T01:00", 0), offset: 7200),
        ]))
        XCTAssertEqual(east.zoneOffset(at: H.m("2026-03-29T01:59")), 3600)
        XCTAssertEqual(east.zoneOffset(at: H.m("2026-03-29T02:30")), 3600)
        XCTAssertEqual(east.zoneOffset(at: H.m("2026-03-29T03:00")), 7200)
        // A night is placed by the offset at its start.
        XCTAssertEqual(night(map, "2026-10-31T23:00", "2026-11-01T07:00"), .placed(offset: -18000))
        XCTAssertEqual(night(map, "2026-03-07T23:00", "2026-03-08T07:00"), .placed(offset: -21600))
        XCTAssertEqual(night(map, "2026-11-01T23:00", "2026-11-02T07:00"), .placed(offset: -21600))
    }

    // MARK: - Night edges

    func testNightEdgeToleranceIs120Seconds() {
        XCTAssertEqual(RingClockMap.nightEdgeToleranceSeconds, 120)
        let start = "2026-10-31T23:00"
        func fallBack(_ setWall: String) -> RingClockMap {
            RingClockMap(sets: [H.set("2026-10-31T07:40:00", -18000), H.set(setWall, -21600)], zone: H.central)
        }
        // End edge: a set at 07:35:00 new time is 13:35:00 UTC; a night ending 08:37 on the old clock ends
        // 120 seconds after it, and one second more is too much.
        XCTAssertEqual(night(fallBack("2026-11-01T07:35:00"), start, "2026-11-01T08:37"), .placed(offset: -18000))
        XCTAssertEqual(night(fallBack("2026-11-01T07:34:59"), start, "2026-11-01T08:37"), .outside)
        // Start edge: a night from 07:33 new time starts 120 seconds before the set.
        XCTAssertEqual(night(fallBack("2026-11-01T07:35:00"), "2026-11-01T07:33", "2026-11-01T09:00"),
                       .placed(offset: -21600))
        XCTAssertEqual(night(fallBack("2026-11-01T07:35:01"), "2026-11-01T07:33", "2026-11-01T09:00"), .outside)
    }

    // MARK: - How candidates are counted

    func testSameOffsetFirstEntryJoinsPreLog() {
        // A first entry whose offset equals the zone's: the pre-log segment and segment 0 are one, so the
        // slot holding the set moment and a night across it are placed.
        let same = RingClockMap(sets: [H.set("2026-11-17T03:00:30", -21600)], zone: H.fixed(-21600))
        XCTAssertEqual(slot(same, "2026-11-17T03:00"), .placed(offset: -21600))
        XCTAssertEqual(night(same, "2026-11-16T23:00", "2026-11-17T07:00"), .placed(offset: -21600))
        // The same log with zone rules of another offset: two offsets fit the slot, none the night.
        let other = RingClockMap(sets: [H.set("2026-11-17T03:00:30", -21600)], zone: H.fixed(-18000))
        XCTAssertEqual(slot(other, "2026-11-17T03:00"), .ambiguous)
        XCTAssertEqual(night(other, "2026-11-16T23:00", "2026-11-17T07:00"), .outside)
    }

    func testCandidatesCountOffsetsNotSegments() {
        // -21600 before, -18000 for five minutes from 14:05:00 UTC, then -21600 again from 14:10:00 UTC.
        let map = RingClockMap(sets: [H.set("2026-06-10T09:05:00", -18000), H.set("2026-06-10T08:10:00", -21600)],
                               zone: H.fixed(-21600))
        XCTAssertEqual(map.entries.count, 2)
        // 08:00 read with -21600 is 14:00 to 14:15 UTC: it overlaps the pre-log segment and the last segment,
        // both -21600, and read with -18000 it misses the five minutes. One offset: placed.
        XCTAssertEqual(slot(map, "2026-06-10T08:00"), .placed(offset: -21600))
        // 09:00 fits the five minutes with -18000 and the last segment with -21600: two offsets.
        XCTAssertEqual(slot(map, "2026-06-10T09:00"), .ambiguous)
    }

    func testSkipResults() {
        // Two different offsets fit: .ambiguous, for a slot (the fall-back case) and for a night.
        let fall = RingClockMap(sets: [H.set("2026-10-31T07:40:00", -18000), H.set("2026-11-01T07:35:00", -21600)],
                                zone: H.central)
        XCTAssertEqual(slot(fall, "2026-11-01T08:00"), .ambiguous)
        // Offsets 60 seconds apart: a two-minute night at the set moment fits both within the edges.
        let close = RingClockMap(sets: [H.set("2026-06-10T08:01:30", -21540)], zone: H.fixed(-21600))
        XCTAssertEqual(night(close, "2026-06-10T08:00", "2026-06-10T08:02"), .ambiguous)
        // No offset fits: .outside, for a slot the ring's clock skipped over and for a night across a set.
        let east = RingClockMap(sets: [H.set("2026-06-10T09:00:20", 3600)], zone: H.fixed(-21600))
        XCTAssertEqual(slot(east, "2026-06-10T05:00"), .outside)
        XCTAssertEqual(night(east, "2026-06-09T23:00", "2026-06-10T10:00"), .outside)
        // A night that ends before it starts fits nothing; an empty slot overlaps nothing.
        XCTAssertEqual(night(fall, "2026-06-10T08:00", "2026-06-10T07:59"), .outside)
        XCTAssertEqual(fall.placeSlot(start: H.m("2026-06-10T08:00"), minutes: 0), .outside)
    }

    func testLogOrderAndEqualMoments() {
        // Entries are sorted by real moment, whatever the log order.
        let a = H.set("2026-06-09T07:40:00", -21600)
        let b = H.set("2026-06-10T14:00:00", -43200)
        XCTAssertEqual(RingClockMap(sets: [b, a], zone: H.fixed(-21600)).entries, [a, b])
        // Two entries at the same real moment (14:00 UTC): only the later one in the log is kept.
        let x = H.set("2026-06-12T09:00:00", -18000)
        let y = H.set("2026-06-12T08:00:00", -21600)
        XCTAssertEqual(x.moment, y.moment)
        XCTAssertEqual(RingClockMap(sets: [x, y], zone: H.fixed(0)).entries, [y])
        XCTAssertEqual(RingClockMap(sets: [y, x], zone: H.fixed(0)).entries, [x])
        // After an earlier -21600 entry, [x, y] leaves only that entry: x is dropped, then y has its offset.
        XCTAssertEqual(RingClockMap(sets: [a, x, y], zone: H.fixed(0)).entries, [a])
    }

    func testHomeAwayAndHomeAgain() {
        // The set back home has the first entry's offset but not the offset of the entry just before it, so
        // it is kept, and the days after it are placed with the home offset.
        let home = H.set("2026-06-09T07:40:00", -21600)
        let away = H.set("2026-06-10T14:00:00", -43200)
        let back = H.set("2026-06-14T09:00:00", -21600)
        let map = RingClockMap(sets: [home, away, back], zone: H.fixed(-21600))
        XCTAssertEqual(map.entries, [home, away, back])
        XCTAssertEqual(slot(map, "2026-06-15T12:00"), .placed(offset: -21600))
        XCTAssertEqual(night(map, "2026-06-15T23:00", "2026-06-16T07:00"), .placed(offset: -21600))
    }

    func testFixedRulesZone() {
        let zone = FixedRulesZone(identifier: "Test/Steps", steps: [(fromUnix: 1000, offset: 3600), (fromUnix: 0, offset: -3600)])
        XCTAssertEqual(zone.identifier, "Test/Steps")
        XCTAssertEqual(zone.secondsFromGMT(atUnix: -5), -3600)    // before the first step: the first offset
        XCTAssertEqual(zone.secondsFromGMT(atUnix: 999), -3600)
        XCTAssertEqual(zone.secondsFromGMT(atUnix: 1000), 3600)
        XCTAssertEqual(FixedRulesZone(identifier: "Test/None", steps: []).secondsFromGMT(atUnix: 5), 0)
        XCTAssertEqual(H.central.secondsFromGMT(atUnix: H.springChange - 1), -21600)
        XCTAssertEqual(H.central.secondsFromGMT(atUnix: H.springChange), -18000)
        XCTAssertEqual(H.central.secondsFromGMT(atUnix: H.fallChange), -21600)
    }
}
