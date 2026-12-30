import Foundation
import XCTest
@testable import RingDiaryCore

/// Tags, check-ins and experiments in Your backups: what goes in, and what a restore adds. Made-up days in temporary
/// folders only.
final class SavedEntriesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("saved-entries-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func file(_ kind: SavedEntries.Kind) -> URL { folder.appendingPathComponent(kind.fileName) }
    private func bytes(_ kind: SavedEntries.Kind) -> Data? { try? Data(contentsOf: file(kind)) }

    private func tags(_ days: [String: [String]]) -> Data { DayTagFile.encode(DayTagLog(days: days)) }
    private func checkIns(_ days: [String: MorningFeeling]) -> Data { MorningCheckInFile.encode(MorningCheckInLog(days: days)) }
    private func experiments(_ list: [PersonalExperiment]) -> Data { ExperimentFile.encode(ExperimentLog(experiments: list)) }
    private func alcohol(_ start: String, days: Int = 14, ended: String? = nil) -> PersonalExperiment {
        PersonalExperiment(habit: .tag(.alcohol), startDay: start, targetDays: days, endedDay: ended)
    }

    /// Backed up and brought back on an empty phone, every file is there again, an answer about the amount included.
    func testABackupComesBackWholeOnANewPhone() throws {
        let made: [SavedEntries.Kind: Data] = [
            .tags: tags(["2026-12-01": ["alcohol", "alcohol:3_or_more"], "2026-12-02": ["alcohol:no"], "2026-12-03": ["nothing"], "2026-12-04": ["gym"]]),
            .checkIns: checkIns(["2026-12-02": .great, "2026-12-03": .low]),
            .experiments: experiments([alcohol("2026-12-01"), PersonalExperiment(habit: .bedtime, startDay: "2026-11-03", targetDays: 28)]),
        ]
        for (kind, data) in made { try data.write(to: file(kind)) }
        try Data("not taken along".utf8).write(to: folder.appendingPathComponent("dreams.json"))
        let backup = try SavedEntries.files(in: folder)
        XCTAssertEqual(backup, Dictionary(uniqueKeysWithValues: made.map { ($0.key.fileName, $0.value) }))
        for kind in SavedEntries.Kind.allCases { try FileManager.default.removeItem(at: file(kind)) }

        let restored = SavedEntries.restore(backup, to: folder)
        XCTAssertEqual(restored.map(\.line), ["Tagged days: 4 new, 0 already here", "Morning check-ins: 2 new, 0 already here",
                                              "Experiments: 2 new, 0 already here"])
        for (kind, data) in made { XCTAssertEqual(bytes(kind), data, kind.rawValue) }
    }

    /// 14 days that 0.7.0 saved, then 7 evening walks and 7 days without one. Wherever they are brought back, the old days
    /// say nothing about walks and the others still do.
    func testADayKeepsWhichTagsItCouldHaveOnAnotherPhone() throws {
        func day(_ n: Int) -> String { IsoDay.iso(IsoDay.days("2026-12-01")! + n)! }
        var made = DayTagLog()
        for n in 0..<28 { if n >= 14, n % 2 == 0 { made.toggle(.eveningWalk, on: day(n)) } else { made.toggleNothing(on: day(n)) } }
        made = made.savedBy070(before: day(14))
        // An empty phone; one that has 0.7.1 for longer; one where 0.7.0 saved the last two days itself.
        for here in [[:], [day(-20): ["travel", "new_tags_shown"]], [day(26): ["nothing"], day(27): ["nothing"]]] {
            try? FileManager.default.removeItem(at: file(.tags))
            try tags(here).write(to: file(.tags))
            XCTAssertEqual(SavedEntries.restore(["day-tags.json": DayTagFile.encode(made)], to: folder).count, 1)
            let log = try XCTUnwrap(DayTagFile.read(file(.tags)).shownLog)
            XCTAssertEqual(log.days, here.merging(made.days) { mine, _ in mine })
            XCTAssertEqual((0..<28).filter { log.counts(for: .eveningWalk, on: day($0)) }, Array(14..<(here[day(26)] == nil ? 28 : 26)))
            XCTAssertEqual((0..<28).filter { log.counts(for: .alcohol, on: day($0)) }, Array(0..<28))
        }
    }

    func testOnlyWhatIsThereGoesIntoABackup() throws {
        XCTAssertEqual(try SavedEntries.files(in: folder), [:])
        try tags(["2026-12-01": ["travel"]]).write(to: file(.tags))
        XCTAssertEqual(try SavedEntries.files(in: folder).keys.sorted(), ["day-tags.json"])
        // Bytes this version can't read go along as they are.
        try Data("{broken".utf8).write(to: file(.experiments))
        XCTAssertEqual(try SavedEntries.files(in: folder)["experiments.json"], Data("{broken".utf8))
    }

    /// Without this a copy without tags would take the place of an earlier one of the same day that has them.
    func testAFileThatCantBeReadStopsTheBackup() throws {
        try tags(["2026-12-01": ["travel"]]).write(to: file(.tags))
        XCTAssertThrowsError(try SavedEntries.files(in: folder, reading: { _ in throw CocoaError(.fileReadNoPermission) })) {
            XCTAssertEqual($0 as? SavedEntries.Unreadable, SavedEntries.Unreadable())
        }
    }

    /// Promise D7, for random made-up entries on both sides: nothing that is here changes, everything else comes, and
    /// the second restore writes nothing.
    func test_D7_aRestoreOnlyAddsTagsCheckInsAndExperiments() throws {
        var state: UInt64 = 0
        func next(_ n: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(n))
        }
        func random() -> (DayTagLog, MorningCheckInLog, ExperimentLog) {
            var tags = DayTagLog(), answers = MorningCheckInLog(), experiments = ExperimentLog()
            for d in 0..<30 {
                let day = IsoDay.iso(20_700 + d)!
                for _ in 0..<next(4) { tags.pick([.no, .yes(nil), .yes(next(3))][next(3)], for: TagKind.allCases[next(3)], on: day) }
                if next(3) > 0 { answers.select(MorningFeeling.allCases[next(4)], on: day) }
                if next(8) == 0 {
                    experiments.start(ExperimentHabit.all[next(5)], today: day, targetDays: [14, 28][next(2)], mode: [.days, .habit][next(2)])
                }
            }
            return (tags, answers, experiments)
        }
        for seed: UInt64 in 1...25 {
            state = seed
            let here = random(), there = random()
            try DayTagFile.encode(here.0).write(to: file(.tags))
            try MorningCheckInFile.encode(here.1).write(to: file(.checkIns))
            try ExperimentFile.encode(here.2).write(to: file(.experiments))
            let backup = ["day-tags.json": DayTagFile.encode(there.0), "morning-checkins.json": MorningCheckInFile.encode(there.1),
                          "experiments.json": ExperimentFile.encode(there.2)]
            _ = SavedEntries.restore(backup, to: folder)
            let tags = try XCTUnwrap(DayTagFile.read(file(.tags)).shownLog).days
            let answers = try XCTUnwrap(MorningCheckInFile.read(file(.checkIns)).shownLog).days
            let list = try XCTUnwrap(ExperimentFile.read(file(.experiments)).shownLog).experiments
            XCTAssertEqual(tags, here.0.days.merging(there.0.days) { mine, _ in mine }, "seed \(seed)")
            XCTAssertEqual(answers, here.1.days.merging(there.1.days) { mine, _ in mine }, "seed \(seed)")
            XCTAssertEqual(Array(list.prefix(here.2.experiments.count)), here.2.experiments, "seed \(seed)")
            let mine = Set(here.2.experiments.map(\.id))
            XCTAssertEqual(Array(list.dropFirst(here.2.experiments.count)), there.2.experiments.filter { !mine.contains($0.id) }, "seed \(seed)")
            let after = SavedEntries.Kind.allCases.map(bytes)
            for r in SavedEntries.restore(backup, to: folder) {
                guard case .added(let n) = r.outcome else { return XCTFail("\(r)") }
                XCTAssertEqual(n.new, 0)
            }
            XCTAssertEqual(SavedEntries.Kind.allCases.map(bytes), after)
        }
    }

    func testAPhonesOwnEntryStaysAsItIs() throws {
        try tags(["2026-12-01": ["alcohol"], "2026-12-02": ["travel"]]).write(to: file(.tags))
        try experiments([alcohol("2026-12-01", ended: "2026-12-09")]).write(to: file(.experiments))
        let restored = SavedEntries.restore(["day-tags.json": tags(["2026-12-01": ["alcohol", "alcohol:2"], "2026-12-02": ["travel"], "2026-12-05": ["nothing"]]),
                                             "experiments.json": experiments([alcohol("2026-12-01"), alcohol("2026-11-01")])], to: folder)
        XCTAssertEqual(restored.map(\.line), ["Tagged days: 1 new, 1 already here, 1 kept as they are on this phone",
                                              "Experiments: 1 new, 0 already here, 1 kept as they are on this phone"])
        XCTAssertEqual(ExperimentFile.read(file(.experiments)).shownLog?.experiments, [alcohol("2026-12-01", ended: "2026-12-09"), alcohol("2026-11-01")])
        XCTAssertNil(bytes(.checkIns), "a backup without check-ins makes no file")
    }

    func testABackupThatCantBeReadChangesNothing() throws {
        let mine = tags(["2026-12-01": ["alcohol"]])
        try mine.write(to: file(.tags))
        let newer = Data(#"{"days":{"2026-12-02":["travel"]},"kind":"ring-diary-tags","schema":9}"#.utf8)
        let restored = SavedEntries.restore(["day-tags.json": newer, "experiments.json": Data("{".utf8), "other.json": Data()], to: folder)
        XCTAssertEqual(restored.map(\.outcome), [.notReadable, .notReadable])
        XCTAssertEqual(restored.first?.line, "Tagged days: this version of the app can't read them, so none were added")
        XCTAssertEqual(bytes(.tags), mine)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["day-tags.json"])
    }

    /// A damaged file here is kept in a copy first, as at any other save.
    func testADamagedFileHereIsKeptAside() throws {
        try Data("{broken".utf8).write(to: file(.tags))
        XCTAssertEqual(SavedEntries.restore(["day-tags.json": tags(["2026-12-01": ["travel"]])], to: folder).map(\.outcome), [.added(AddedEntries(new: 1))])
        XCTAssertEqual(DayTagFile.read(file(.tags)), .log(DayTagLog(days: ["2026-12-01": ["travel"]])))
        XCTAssertEqual(try Data(contentsOf: DayTagFile.damagedCopyURL(for: file(.tags))), Data("{broken".utf8))
    }

    /// One entry that this version can't read, here or in the backup: the file here is kept in a copy, and the count is said.
    func testAnEntryThatCantBeReadIsKeptAndSaid() throws {
        let days = Data(#"{"days":{"2026-12-01":["alcohol"],"2026-12-02":"travel"},"kind":"ring-diary-tags","schema":1}"#.utf8)
        let answers = Data(#"{"days":{"2026-12-01":"good","2026-12-02":"fine"},"kind":"ring-diary-morning-checkins","schema":1}"#.utf8)
        try days.write(to: file(.tags))
        try answers.write(to: file(.checkIns))
        let new = ["day-tags.json": tags(["2026-12-03": ["travel"]]), "morning-checkins.json": checkIns(["2026-12-03": .great])]
        XCTAssertEqual(SavedEntries.restore(new, to: folder).map(\.outcome), [.added(AddedEntries(new: 1)), .added(AddedEntries(new: 1))])
        XCTAssertEqual(DayTagFile.read(file(.tags)), .log(DayTagLog(days: ["2026-12-01": ["alcohol"], "2026-12-03": ["travel"]])))
        XCTAssertEqual(MorningCheckInFile.read(file(.checkIns)), .log(MorningCheckInLog(days: ["2026-12-01": .good, "2026-12-03": .great])))
        XCTAssertEqual(try Data(contentsOf: DayTagFile.damagedCopyURL(for: file(.tags))), days)
        XCTAssertEqual(try Data(contentsOf: MorningCheckInFile.damagedCopyURL(for: file(.checkIns))), answers)

        let newer = Data(String(decoding: experiments([alcohol("2026-12-01"), alcohol("2026-11-01")]), as: UTF8.self)
            .replacingOccurrences(of: #""start_day":"2026-12-01""#, with: #""mode":"weeks","start_day":"2026-12-01""#).utf8)
        let old = SavedEntries.restore(["day-tags.json": days, "experiments.json": newer], to: folder)
        XCTAssertEqual(old.map(\.line), ["Tagged days: 0 new, 1 already here, 1 that this version of the app can't read",
                                         "Experiments: 1 new, 0 already here, 1 that this version of the app can't read"])
    }

    /// The phone's own answers stay as they are, also next to one that can't be read (promise D7).
    func test_D7_aBadAnswerHereLeavesTheOthersAsTheyAre() throws {
        let mine = Data(#"{"days":{"2026-12-01":"great","2026-12-02":3,"2026-12-03":"okay"},"kind":"ring-diary-morning-checkins","schema":1}"#.utf8)
        try mine.write(to: file(.checkIns))
        let backup = ["morning-checkins.json": checkIns(["2026-12-01": .low, "2026-12-04": .good])]
        XCTAssertEqual(SavedEntries.restore(backup, to: folder).map(\.outcome), [.added(AddedEntries(new: 1, kept: 1))])
        XCTAssertEqual(MorningCheckInFile.read(file(.checkIns)),
                       .log(MorningCheckInLog(days: ["2026-12-01": .great, "2026-12-03": .okay, "2026-12-04": .good])))
        XCTAssertEqual(try Data(contentsOf: MorningCheckInFile.damagedCopyURL(for: file(.checkIns))), mine)
    }

    /// Each damage gives another mark, and the tap that follows keeps it.
    func testEveryDamageLeavesItsMark() throws {
        XCTAssertEqual(SavedEntries.damage(in: folder), "")
        try tags(["2026-12-01": ["alcohol"]]).write(to: file(.tags))
        XCTAssertEqual(SavedEntries.damage(in: folder), "")
        var marks = [""]
        func damage(_ kind: SavedEntries.Kind, _ broken: String, tap: Bool = true) throws {
            try Data(broken.utf8).write(to: file(kind))
            let mark = SavedEntries.damage(in: folder)
            XCTAssertFalse(marks.contains(mark), broken)
            marks.append(mark)
            guard tap else { return }
            switch kind {
            case .tags: try DayTagFile.save(DayTagLog(days: ["2026-12-05": ["travel"]]), to: file(kind), was: DayTagFile.read(file(kind)))
            case .checkIns: try MorningCheckInFile.save(MorningCheckInLog(), to: file(kind), was: MorningCheckInFile.read(file(kind)))
            case .experiments: try ExperimentFile.save(ExperimentLog(), to: file(kind), was: ExperimentFile.read(file(kind)))
            }
            XCTAssertEqual(SavedEntries.damage(in: folder), mark, broken)
        }
        let one = #"{"days":{"2026-12-01":3,"2026-12-02":["alcohol"]},"kind":"ring-diary-tags","schema":1}"#
        // One bad day, then another one in a file of the same length, then the whole file, all before anything was tapped.
        // Then the same again, and a day that lost its only tag.
        try damage(.tags, one, tap: false)
        try damage(.tags, #"{"days":{"2026-12-01":["alcohol"],"2026-12-02":3},"kind":"ring-diary-tags","schema":1}"#, tap: false)
        for broken in ["{broken", "{broken", one, #"{"days":{"2026-12-01":[""]},"kind":"ring-diary-tags","schema":1}"#, "{broken", "{", "{broken", "{"] {
            try damage(.tags, broken)
        }
        // One wrong letter in what only says before or after the score.
        try damage(.checkIns, #"{"days":{"2026-12-01":"good"},"kind":"ring-diary-morning-checkins","order":{"2026-12-01":"bef0re"},"schema":1}"#)
        for _ in 0..<2 {
            try damage(.checkIns, "{")
            try damage(.experiments, "{")
        }
    }

    // MARK: - Two backups of one day (issue 282)

    private func whole() -> [String: Data] {
        ["day-tags.json": tags(["2026-12-01": ["alcohol"], "2026-12-02": ["travel"]]),
         "morning-checkins.json": checkIns(["2026-12-01": .good, "2026-12-02": .low]),
         "experiments.json": experiments([alcohol("2026-12-01"), alcohol("2026-11-01")])]
    }

    func testABackupHoldsAnEarlierOneWithTheSameDaysAndMore() {
        let earlier = whole()
        XCTAssertTrue(SavedEntries.holdsAll(of: [:], in: [:]))
        XCTAssertTrue(SavedEntries.holdsAll(of: [:], in: earlier))
        XCTAssertTrue(SavedEntries.holdsAll(of: earlier, in: earlier))
        // New days and a new experiment beside the same ones.
        let newer = ["day-tags.json": tags(["2026-12-01": ["alcohol"], "2026-12-02": ["travel"], "2026-12-03": ["travel"]]),
                     "morning-checkins.json": checkIns(["2026-12-01": .good, "2026-12-02": .low, "2026-12-03": .good]),
                     "experiments.json": experiments([alcohol("2026-12-03"), alcohol("2026-12-01"), alcohol("2026-11-01")])]
        XCTAssertTrue(SavedEntries.holdsAll(of: earlier, in: newer))
        XCTAssertFalse(SavedEntries.holdsAll(of: newer, in: earlier))
    }

    /// Two answers for the same day: after a restore the new backup can have the older one, so neither holds the other.
    func test_D3_anotherAnswerForTheSameDayIsNotHeld() {
        let other: [(SavedEntries.Kind, Data)] = [
            (.tags, tags(["2026-12-01": ["nothing"], "2026-12-02": ["travel"]])),
            (.tags, tags(["2026-12-01": ["alcohol", "travel"], "2026-12-02": ["travel"]])),
            (.checkIns, checkIns(["2026-12-01": .great, "2026-12-02": .low])),
            (.experiments, experiments([alcohol("2026-12-01", ended: "2026-12-03"), alcohol("2026-11-01")])),
        ]
        for (kind, data) in other {
            var changed = whole()
            changed[kind.fileName] = data
            XCTAssertFalse(SavedEntries.holdsAll(of: whole(), in: changed), kind.rawValue)
            XCTAssertFalse(SavedEntries.holdsAll(of: changed, in: whole()), kind.rawValue)
        }
        // The same answer, with whether it came before or after the score: that has to be there too.
        func ordered(_ order: String) -> [String: Data] {
            let days = #"{"2026-12-01":"good","2026-12-02":"low"}"#
            let text = #"{"days":\#(days),"kind":"ring-diary-morning-checkins","order":{"2026-12-01":"\#(order)"},"schema":1}"#
            return whole().merging(["morning-checkins.json": Data(text.utf8)]) { $1 }
        }
        XCTAssertTrue(SavedEntries.holdsAll(of: whole(), in: ordered("before")))
        XCTAssertFalse(SavedEntries.holdsAll(of: ordered("before"), in: whole()))
        XCTAssertFalse(SavedEntries.holdsAll(of: ordered("before"), in: ordered("after")))
    }

    /// Before an old copy is cleared out: an answer changed since is no reason to keep it, a missing day or experiment is.
    func test_D10_anAnswerChangedSinceDoesntKeepAnOldCopy() {
        var changed = ["day-tags.json": tags(["2026-12-01": ["nothing"], "2026-12-02": ["travel"]]),
                       "morning-checkins.json": checkIns(["2026-12-01": .great, "2026-12-02": .low]),
                       "experiments.json": experiments([alcohol("2026-12-01", ended: "2026-12-03"), alcohol("2026-11-01")])]
        XCTAssertFalse(SavedEntries.holdsAll(of: whole(), in: changed))
        XCTAssertTrue(SavedEntries.holdsAll(of: whole(), in: changed, changedSince: true))
        let less = ["day-tags.json": tags(["2026-12-02": ["travel"]]), "morning-checkins.json": checkIns(["2026-12-01": .good]),
                    "experiments.json": experiments([alcohol("2026-11-01")])]
        for kind in SavedEntries.Kind.allCases {
            let was = changed[kind.fileName]
            for now in [less[kind.fileName], Data("{".utf8), nil] {
                changed[kind.fileName] = now
                XCTAssertFalse(SavedEntries.holdsAll(of: whole(), in: changed, changedSince: true), kind.rawValue)
            }
            changed[kind.fileName] = was
            // The old one can't be read: it stays.
            XCTAssertFalse(SavedEntries.holdsAll(of: whole().merging([kind.fileName: Data("{".utf8)]) { $1 }, in: changed, changedSince: true))
        }
        // Whether the check-in came before or after the score is part of the answer.
        func ordered(_ order: String) -> [String: Data] {
            ["morning-checkins.json": Data(#"{"days":{"2026-12-01":"good"},"kind":"ring-diary-morning-checkins","order":{"2026-12-01":"\#(order)"},"schema":1}"#.utf8)]
        }
        XCTAssertFalse(SavedEntries.holdsAll(of: ordered("before"), in: ordered("after")))
        XCTAssertTrue(SavedEntries.holdsAll(of: ordered("before"), in: ordered("after"), changedSince: true))
    }

    /// The history of the finding: the newer answer is only in today's copy, the phone has the older one from a restore.
    func test_D3_anOlderAnswerFromARestoreDoesntHoldTheNewerOne() throws {
        XCTAssertEqual(SavedEntries.restore(whole(), to: folder).count, 3)
        let newer = ["experiments.json": experiments([alcohol("2026-12-01", ended: "2026-12-03"), alcohol("2026-11-01")])]
        XCTAssertFalse(SavedEntries.holdsAll(of: newer, in: try SavedEntries.files(in: folder)))
        // Restoring today's copy keeps this phone's own answer, so the two still differ.
        XCTAssertEqual(SavedEntries.restore(newer, to: folder).first?.outcome, .added(AddedEntries(new: 0, same: 1, kept: 1, unread: 0)))
        XCTAssertFalse(SavedEntries.holdsAll(of: newer, in: try SavedEntries.files(in: folder)))
    }

    /// A file that is there and can be read, with a day or an experiment less than before.
    func test_D3_aBackupWithoutAnEarlierDayDoesntHoldThatOne() {
        let less = ["day-tags.json": tags(["2026-12-02": ["travel"]]), "morning-checkins.json": checkIns(["2026-12-01": .good]),
                    "experiments.json": experiments([alcohol("2026-11-01")])]
        for kind in SavedEntries.Kind.allCases {
            var new = whole()
            new[kind.fileName] = less[kind.fileName]
            XCTAssertFalse(SavedEntries.holdsAll(of: whole(), in: new), kind.rawValue)
            XCTAssertTrue(SavedEntries.holdsAll(of: new, in: whole()), kind.rawValue)
            new[kind.fileName] = nil
            XCTAssertFalse(SavedEntries.holdsAll(of: whole(), in: new), kind.rawValue)
        }
    }

    /// What can't be read may be a loss, so it isn't held, unless it is there byte for byte.
    func test_D3_aFileThatCantBeReadIsHeldOnlyByTheSameOne() {
        let broken: [(SavedEntries.Kind, String)] = [
            (.tags, "{"), (.checkIns, "{"), (.experiments, "{"),
            (.tags, #"{"days":{"2026-12-01":["alcohol"],"2026-12-02":3},"kind":"ring-diary-tags","schema":1}"#),
            (.checkIns, #"{"days":{"2026-12-01":"good","2026-12-02":"fine"},"kind":"ring-diary-morning-checkins","schema":1}"#),
            (.checkIns, #"{"days":{"2026-12-01":"good"},"kind":"ring-diary-morning-checkins","order":{"2026-12-01":"bef0re"},"schema":1}"#),
            (.experiments, #"{"experiments":[{"id":"x"}],"kind":"ring-diary-experiments","schema":1}"#),
        ]
        for (kind, text) in broken {
            var earlier = whole()
            earlier[kind.fileName] = Data(text.utf8)
            XCTAssertTrue(SavedEntries.holdsAll(of: earlier, in: earlier), text)
            XCTAssertFalse(SavedEntries.holdsAll(of: earlier, in: whole()), text)
        }
        XCTAssertFalse(SavedEntries.holdsAll(of: whole(), in: whole().merging(["day-tags.json": Data("{".utf8)]) { $1 }))
        let other = ["other.json": Data("a".utf8)]
        XCTAssertTrue(SavedEntries.holdsAll(of: other, in: other))
        XCTAssertFalse(SavedEntries.holdsAll(of: other, in: ["other.json": Data("b".utf8)]))
    }

    func testASaveThatFailsIsSaid() throws {
        let gone = folder.appendingPathComponent("missing", isDirectory: true)
        let restored = SavedEntries.restore(["day-tags.json": tags(["2026-12-01": ["travel"]])], to: gone)
        XCTAssertEqual(restored.map(\.outcome), [.notSaved])
        XCTAssertEqual(restored.first?.line, "Tagged days: could not be saved on this phone. Restore this backup again to add them")
    }

    func testTheTitleOnlySaysNothingNewWhenThatIsTrue() {
        func title(_ outcome: SavedEntries.Outcome) -> String {
            HistoryImportWording.title(added: "0", alreadyImported: true, from: .phoneBackup, entries: [.init(kind: .tags, outcome: outcome)])
        }
        XCTAssertEqual(title(.added(AddedEntries(new: 0, same: 3, kept: 1))), "That backup is already here. Nothing new to add.")
        for outcome in [SavedEntries.Outcome.added(AddedEntries(new: 1)), .added(AddedEntries(same: 2, unread: 1)), .notSaved, .notReadable] {
            XCTAssertEqual(title(outcome), "The readings in that backup are already here.")
        }
    }

    // MARK: another file that goes with them

    /// The corrected sleep times: RingKit reads them, so their name and rules come from outside.
    func testAnotherFileGoesWithThem() throws {
        try tags(["2026-12-01": ["travel"]]).write(to: file(.tags))
        XCTAssertEqual(try SavedEntries.files(in: folder, others: ["other.json"]).keys.sorted(), ["day-tags.json"])
        try Data("times".utf8).write(to: folder.appendingPathComponent("other.json"))
        XCTAssertEqual(try SavedEntries.files(in: folder, others: ["other.json"])["other.json"], Data("times".utf8))
        XCTAssertThrowsError(try SavedEntries.files(in: folder, others: ["other.json"], reading: {
            if $0.lastPathComponent == "other.json" { throw CocoaError(.fileReadNoPermission) }
            return try Data(contentsOf: $0)
        }))
        // A restore here passes over it.
        XCTAssertEqual(SavedEntries.restore(["other.json": Data("times".utf8)], to: folder), [])
    }

    func testAnEarlierCopyWithAnotherFileIsHeldByItsOwnRule() {
        let was = ["other.json": Data("a".utf8)], now = ["other.json": Data("ab".utf8)]
        XCTAssertFalse(SavedEntries.holdsAll(of: was, in: now))
        XCTAssertTrue(SavedEntries.holdsAll(of: was, in: now, others: ["other.json": { $1.starts(with: $0) }]))
        XCTAssertFalse(SavedEntries.holdsAll(of: now, in: was, others: ["other.json": { $1.starts(with: $0) }]))
        XCTAssertFalse(SavedEntries.holdsAll(of: was, in: [:], others: ["other.json": { _, _ in true }]))
    }

    /// Damage to it makes another mark. Without any, the mark is what it was, so an update sets no copy aside.
    func testDamageToAnotherFileCounts() throws {
        XCTAssertEqual(SavedEntries.damage(in: folder, others: ["other.json": nil]), "")
        try Data("{".utf8).write(to: file(.tags))
        let tagsOnly = SavedEntries.damage(in: folder)
        XCTAssertEqual(SavedEntries.damage(in: folder, others: ["other.json": nil]), tagsOnly)
        let both = SavedEntries.damage(in: folder, others: ["other.json": Data("{broken".utf8)])
        XCTAssertNotEqual(both, tagsOnly)
        // Its bytes are kept beside it by the next save: still the same damage.
        try Data("{broken".utf8).write(to: folder.appendingPathComponent("other.json.damaged"))
        XCTAssertEqual(SavedEntries.damage(in: folder, others: ["other.json": nil]), both)
    }

    func testWhatBecameOfTheSleepTimes() {
        XCTAssertEqual(SavedEntries.Restored(sleepTimes: .added(AddedEntries(new: 2, same: 1, kept: 1))).line,
                       "Corrected sleep times: 2 new, 1 already here, 1 kept as they are on this phone")
        XCTAssertEqual(SavedEntries.Restored(sleepTimes: .notSaved).line,
                       "Corrected sleep times: could not be saved on this phone. Restore this backup again to add them")
    }
}
