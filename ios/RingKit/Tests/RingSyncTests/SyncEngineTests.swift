// RingSyncTests: the sync engine against FakeRing. Synthetic data only; time is virtual.
import Foundation
import XCTest
@testable import RingSync
import RingKit

final class SyncEngineTests: XCTestCase {
    let today = SyncFixture.today

    // MARK: A healthy ring

    func testAFullReadOnlySyncPullsEverythingInThePlansOrder() async throws {
        let h = try SyncHarness()
        let result = await h.run()

        XCTAssertEqual(result.outcome, .complete)
        XCTAssertNil(result.failure)
        XCTAssertEqual(result.mode, .readOnly)
        XCTAssertEqual(result.rows, SyncFixture.fullRows)
        XCTAssertEqual(result.battery, BatteryStatus(percent: 76, charging: false))
        XCTAssertEqual(result.startedAt, SyncFixture.start.minute)
        XCTAssertGreaterThan(result.duration, .zero)

        // Battery, the five settings reads, the history, battery again. No clock set in read-only mode.
        let expected: [RingCommand] = [.battery] + SettingKind.allCases.map { .settingsRead($0) }
            + SyncPlan.historyCommands(scope: .full, today: today) + [.battery]
        XCTAssertEqual(h.fake.commands, expected)
        XCTAssertEqual(SyncPlan.historyCommands(scope: .full, today: today).count, 7 * 3 + 1 + 3)
        XCTAssertTrue(result.todaysStepsRead)

        // Everything stored: the rows, the raw replies and the run.
        XCTAssertEqual(try h.count("hr"), 154)
        XCTAssertEqual(try h.count("hrv"), 336)
        XCTAssertEqual(try h.count("steps"), 21)
        XCTAssertEqual(try h.rawCount(label: "steps:0"), 4)
        XCTAssertEqual(try h.rawCount(label: "hr:\(today.iso)"), 3)
        XCTAssertEqual(try h.rawCount(label: "stress:\(today.iso)"), 6)
        XCTAssertEqual(try h.rawCount(label: "big:sleep"), 2)
        XCTAssertEqual(try h.rawCount(label: "big:temp"), 3)
        XCTAssertNotNil(try h.history.sleepRecord(for: today))
        let runs = try h.runs()
        XCTAssertEqual(runs.map(\.status), ["ok"])
        XCTAssertFalse(h.history.database.deletesBlocked)
        XCTAssertEqual(try h.history.batteryReadings().map(\.percent), [76])

        // The settings the ring reported.
        XCTAssertEqual(result.settings, h.fake.settings)
        XCTAssertEqual(result.settingsDrift, [])

        // Connected once, disconnected once, the packet-size indicator seen and ignored.
        XCTAssertEqual(h.fake.connectCount, 1)
        XCTAssertEqual(h.fake.disconnectCount, 1)
        XCTAssertEqual(result.unsolicitedPackets, 1)
        XCTAssertEqual(result.badPackets, 0)
        XCTAssertFalse(result.systemHold)
    }

    func testAFullPullReadsTodayAndLastNightBeforeTheOlderDays() throws {
        // Today's block first, in the order a today-only sync that reads the night again uses, then days
        // 1...6, each as before. Nothing added or dropped: the same 25 requests.
        let full = SyncPlan.historyCommands(scope: .full, today: today)
        let night = SyncPlan.historyCommands(scope: .todayOnly, today: today, rereadNight: true)
        XCTAssertEqual(Array(full.prefix(night.count)), night)
        XCTAssertEqual(night, [.activity(daysAgo: 0), .hrLog(day: today), .hrv(daysAgo: 0), .stress,
                               .v2(.sleep), .v2(.spo2), .v2(.temperature)])
        var older: [RingCommand] = []
        for n in 1...6 {
            older += [.activity(daysAgo: n), .hrLog(day: try XCTUnwrap(today.adding(days: -n))), .hrv(daysAgo: n)]
        }
        XCTAssertEqual(Array(full.dropFirst(night.count)), older)
        XCTAssertEqual(SyncPlan.todayBlockCount(scope: .full, today: today), night.count)
        for scope in [SyncScope.todayOnly, .todayAndYesterday, .steps(yesterday: true)] {
            XCTAssertNil(SyncPlan.todayBlockCount(scope: scope, today: today), "\(scope)")
        }
    }

    func testAFullPullSaysOnceWhenTodayAndLastNightAreStored() async throws {
        let h = try SyncHarness()
        let block = try XCTUnwrap(SyncPlan.todayBlockCount(scope: .full, today: today))
        // What is stored, and what was asked, at the moment the engine says today is in.
        var sleepStored: Bool?
        var historyAsked: [RingCommand] = []
        let isHistory = Set(SyncPlan.historyCommands(scope: .full, today: today))
        h.progress.onAppend = { [h, today] progress in
            guard progress.todayStored else { return }
            sleepStored = (try? h.history.sleepRecord(for: today)) != nil
            historyAsked = h.fake.commands.filter { isHistory.contains($0) }
        }
        let result = await h.run()
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertEqual(h.progress.all.filter(\.todayStored).count, 1)
        XCTAssertEqual(sleepStored, true)
        XCTAssertEqual(historyAsked, Array(SyncPlan.historyCommands(scope: .full, today: today).prefix(block)))
        // Not before: every report up to it says nothing is stored yet.
        let first = try XCTUnwrap(h.progress.all.firstIndex(where: \.todayStored))
        XCTAssertTrue(h.progress.all[..<first].allSatisfy { !$0.todayStored })
    }

    func testTheEarlyLookNeedsTodaysStepsWhole() async throws {
        // A whole reply: the early report says today's steps are in, so the app may show them with this
        // sync's start as their time.
        let ok = try SyncHarness()
        _ = await ok.run()
        let stored = try XCTUnwrap(ok.progress.all.first(where: \.todayStored))
        XCTAssertTrue(stored.todaysStepsRead)
        XCTAssertTrue(stored.showsTodayEarly)

        // A retry after an earlier partial pull, whose today's steps reply fails this time: the block is
        // still stored, but the app keeps the data as it was (steps and time together) until the end.
        let cut = try SyncHarness()
        cut.fake.script(.activity(daysAgo: 0), [])
        var stepsAtReport: Int?
        cut.progress.onAppend = { [cut] progress in
            if progress.todayStored { stepsAtReport = try? cut.count("steps") }
        }
        let result = await cut.run()
        let report = try XCTUnwrap(cut.progress.all.first(where: \.todayStored))
        XCTAssertFalse(report.todaysStepsRead)
        XCTAssertFalse(report.showsTodayEarly)
        XCTAssertFalse(result.todaysStepsRead)
        XCTAssertEqual(stepsAtReport, 0)
        // No other report ever offers the early look.
        XCTAssertTrue(ok.progress.all.filter { !$0.todayStored }.allSatisfy { !$0.showsTodayEarly })
        XCTAssertFalse(SyncProgress(stage: .connecting, completedRequests: 0, plannedRequests: 1,
                                    todaysStepsRead: true).showsTodayEarly)
    }

    func testOnlyAFullPullSaysTodayIsStored() async throws {
        for options in [SyncOptions(scope: .todayOnly), SyncOptions(scope: .todayOnly, rereadNight: true),
                        SyncOptions(scope: .todayAndYesterday), SyncOptions.stepsOnly(yesterday: true)] {
            let h = try SyncHarness()
            _ = await h.run(options)
            XCTAssertFalse(h.progress.all.contains(where: \.todayStored), "\(options.scope)")
        }
    }

    func testReadOnlyModeAsksTheGuardForTheClockSetAndWritesNothing() async throws {
        let h = try SyncHarness(build: .readOnly, marker: .owner)
        let result = await h.run(SyncOptions(setClock: true))

        XCTAssertFalse(h.fake.commands.contains(where: isSetTime))
        XCTAssertFalse(h.fake.writes.contains { $0.bytes.first == RingCommandID.setTime })
        XCTAssertNil(h.fake.clockSetTo)
        XCTAssertNil(result.clockSetTo)
        let refusal = try XCTUnwrap(result.refusals.first)
        XCTAssertTrue(isSetTime(refusal.command))
        XCTAssertEqual(refusal.refusal.kind, .mode)
        // A refusal the mode calls for is not a failure.
        XCTAssertEqual(result.outcome, .complete)
        // And no settings write either, whatever the profile says.
        XCTAssertFalse(h.fake.commands.contains { if case .settingsWrite = $0 { return true }; return false })
    }

    func testOwnerModeSetsTheClockOnlyAfterTheWholeHistory() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        let result = await h.run()

        XCTAssertEqual(result.outcome, .complete)
        XCTAssertEqual(result.mode, .owner)
        let commands = h.fake.commands
        let clockIndex = try XCTUnwrap(commands.firstIndex(where: isSetTime))
        let lastHistory = try XCTUnwrap(commands.lastIndex(where: isHistory))
        XCTAssertGreaterThan(clockIndex, lastHistory)
        XCTAssertEqual(commands.filter(isSetTime).count, 1)
        // Only the closing battery read comes after it.
        XCTAssertEqual(Array(commands[(clockIndex + 1)...]), [.battery])

        let written = try XCTUnwrap(h.fake.clockSetTo)
        XCTAssertEqual(result.clockSetTo, written)
        XCTAssertEqual(h.statuses(result, commands[clockIndex]), [.noReplyNeeded])
        // The set time is the phone's wall clock at that moment, within the guard's 2 minutes.
        XCTAssertLessThanOrEqual(abs(written.secondsSince1970 - SyncFixture.start.secondsSince1970), 120)
    }

    func testOwnerModeDoesNotSetTheClockWhenTheHistoryIsIncomplete() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        h.fake.script(.hrv(daysAgo: 3), [])
        let result = await h.run()

        XCTAssertFalse(h.fake.commands.contains(where: isSetTime))
        XCTAssertNil(h.fake.clockSetTo)
        let refusal = try XCTUnwrap(result.refusals.first)
        XCTAssertEqual(refusal.refusal.kind, .needsHistoryFirst)
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertEqual(result.failure, .incomplete(failedRequests: 1))
    }

    /// The first sync with a new ring: its settings are changed and read back, the time is sent, and then the
    /// connection drops at the closing battery read. The settings and the time are reported as done, the sync
    /// is not complete, and a second one is.
    func testADropAtTheLastRequestKeepsTheSettingsAndTheTimeButIsNotComplete() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        let profile = try SettingsProfile([.heartRate(enabled: true, intervalMinutes: 5)])
        let options = SyncOptions(settingsProfile: profile)
        h.fake.script(.battery, [.uart(SyntheticRing.battery(BatteryStatus(percent: 76, charging: false)))])
        h.fake.script(.battery, [.disconnect("gone")])
        let stopped = await h.run(options)
        XCTAssertNotEqual(stopped.outcome, .complete)
        XCTAssertNotNil(stopped.failure)
        XCTAssertEqual(h.fake.commands.last, .battery)
        XCTAssertNotNil(stopped.clockSetTo)
        XCTAssertTrue(profile.settings.allSatisfy(stopped.settings.contains))

        let retried = await h.run(options)
        XCTAssertEqual(retried.outcome, .complete)
        XCTAssertNil(retried.failure)
    }

    /// The settings were confirmed. A later sync reads one of them and then the connection drops: they stay confirmed,
    /// and the sync after it gets the profile again. If the setting that wasn't read had changed, that sync puts it
    /// back and reads it; if nothing had, it writes nothing. A setting read with another value takes the confirmation back.
    func testAfterASettingsReadCutShortTheNextSyncPutsBackWhatChanged() async throws {
        enum Change: CaseIterable { case none, unread, read }
        for change in Change.allCases {
            let h = try SyncHarness(build: .owner, marker: .owner)
            let profile = try SettingsProfile([.heartRate(enabled: true, intervalMinutes: 30), .spo2(enabled: true),
                                               .stress(enabled: true)])
            /// A whole sync as the app runs it, with what it kept saved and loaded again.
            func sync(_ kept: SettingsKnown) async -> (result: SyncResult, known: SettingsKnown, writes: [RingCommand]) {
                let from = h.fake.commands.count
                let result = await h.run(SyncOptions(settingsProfile: kept.toPass(profile)))
                var known = kept
                known.take(result.settings, for: profile)
                let writes = h.fake.commands[from...].filter { if case .settingsWrite = $0 { return true }; return false }
                return (result, SettingsKnown(confirmed: known.confirmed, unread: known.unread), writes)
            }
            let first = await sync(SettingsKnown())
            XCTAssertEqual(first.result.outcome, .complete)
            XCTAssertEqual(first.known, SettingsKnown(confirmed: true))
            XCTAssertNil(first.known.toPass(profile))

            h.fake.settings = h.fake.settings.map { setting in
                switch (change, setting.kind) {
                case (.unread, .spo2): return .spo2(enabled: false)
                case (.read, .heartRate): return .heartRate(enabled: false, intervalMinutes: 30)
                default: return setting
                }
            }
            h.fake.script(.settingsRead(.spo2), [.disconnect("gone")])
            let cut = await sync(first.known)
            XCTAssertNotNil(cut.result.failure)
            XCTAssertEqual(cut.result.settings.map(\.kind), [.heartRate])
            XCTAssertEqual(cut.writes, [])
            XCTAssertEqual(cut.known, SettingsKnown(confirmed: change != .read, unread: true))

            let retry = await sync(cut.known)
            XCTAssertEqual(retry.result.outcome, .complete)
            switch change {
            case .none: XCTAssertEqual(retry.writes, [])
            case .unread: XCTAssertEqual(retry.writes, [.settingsWrite(.spo2(enabled: true))])
            case .read: XCTAssertEqual(retry.writes, [.settingsWrite(.heartRate(enabled: true, intervalMinutes: 30))])
            }
            XCTAssertEqual(profile.unconfirmed(by: retry.result.settings), [], "read back")
            XCTAssertEqual(retry.known, SettingsKnown(confirmed: true))
        }
    }

    /// One reading that isn't whole can't confirm the profile, and a sync that read no setting changes nothing.
    func testAPartOfTheSettingsIsNoFirstConfirmation() throws {
        let profile = try SettingsProfile([.heartRate(enabled: true, intervalMinutes: 30), .spo2(enabled: true)])
        var known = SettingsKnown()
        known.take([], for: profile)
        XCTAssertEqual(known, SettingsKnown())
        known.take([.heartRate(enabled: true, intervalMinutes: 30)], for: profile)
        XCTAssertEqual(known, SettingsKnown(confirmed: false, unread: true))
        XCTAssertEqual(known.toPass(profile), profile)
    }

    /// The person changes the logging choice while a sync is setting the ring to the one before.
    func testAChoiceMadeWhileASyncRanIsNotConfirmedByIt() throws {
        let ten = try SettingsProfile([.heartRate(enabled: true, intervalMinutes: 10), .spo2(enabled: true)])
        let thirty = try SettingsProfile([.heartRate(enabled: true, intervalMinutes: 30), .spo2(enabled: true)])
        // Ten was sent and confirmed, then thirty was picked: the next sync sends it.
        var known = SettingsKnown(confirmed: false)
        known.take(ten.settings, for: ten, wanted: thirty)
        XCTAssertEqual(known.toPass(thirty), thirty)
        // Ten was sent, its read-back was lost and thirty was picked again: the thirty read before the write confirms nothing.
        known = SettingsKnown(confirmed: false)
        known.take(thirty.settings, for: ten, wanted: thirty)
        XCTAssertEqual(known.toPass(thirty), thirty)
        // The ring had ten for sure, a later read was cut short, and thirty was picked meanwhile: only ten was known.
        known = SettingsKnown(confirmed: true)
        known.take([.heartRate(enabled: true, intervalMinutes: 10)], for: ten, wanted: thirty)
        XCTAssertEqual(known.toPass(thirty), thirty)
        // Changed and changed back: the ring has it.
        known = SettingsKnown(confirmed: false)
        known.take(ten.settings, for: ten, wanted: ten)
        XCTAssertNil(known.toPass(ten))
    }

    /// The connection drops, or the ring answers with an error, right after the time was sent: the ring may have
    /// it, and the result doesn't say that it was set.
    func testATimeThatWentOutWithoutAGoodEndIsNotReportedAsSet() async throws {
        for ending in [FakeRing.Reply.disconnect("gone"), .uart(SyntheticRing.errorReply(0x01))] {
            let h = try SyncHarness(build: .owner, marker: .owner)
            h.fake.script(where: { if case .setTime = $0 { return true }; return false }, [ending])
            let result = await h.run()
            XCTAssertEqual(h.fake.commands.filter(isSetTime).count, 1, "\(ending)")
            XCTAssertNil(result.clockSetTo, "\(ending)")
            XCTAssertNotEqual(result.outcome, .complete, "\(ending)")
        }
    }

    func testTheMarkerLowersAnOwnerBuildToReadOnly() async throws {
        let h = try SyncHarness(build: .owner, marker: .readOnly)
        let result = await h.run()
        XCTAssertEqual(result.mode, .readOnly)
        XCTAssertFalse(h.fake.commands.contains(where: isSetTime))
        XCTAssertEqual(result.outcome, .complete)
    }

    func testEveryWriteIsOneTheGuardPasses() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        let profile = try SettingsProfile([.heartRate(enabled: true, intervalMinutes: 5)])
        _ = await h.run(SyncOptions(liveOpen: true, settingsProfile: profile))
        let clock = try XCTUnwrap(h.fake.clockSetTo)
        let context = GuardContext(buildMode: .owner, markerMode: .owner, hostNow: clock, historyPulled: true)
        XCTAssertFalse(h.fake.writes.isEmpty)
        for write in h.fake.writes {
            XCTAssertEqual(PacketGuard.verdict(write.bytes, characteristic: write.target.uuidString, context: context),
                           .allow, "\(write.command)")
            switch write.characteristic {
            case .uartWrite:
                XCTAssertEqual(write.bytes.count, 16)
                XCTAssertEqual(write.writeKind, .withoutResponse)
                XCTAssertFalse(RingCommandID.neverSent.contains(write.bytes[0]))
            case .v2Write:
                XCTAssertEqual(write.writeKind, .withResponse)
                XCTAssertTrue(PacketGuard.v2Frames.contains(write.bytes))
            default:
                XCTFail("written to \(write.characteristic)")
            }
        }
    }

    func testATodayOnlySyncPullsTodaysUARTHistoryAndTemperature() async throws {
        // Daytime syncs read the skin temperature too, so "Through the day" does not stop at the
        // morning pull. Sleep and SpO2 stay with the morning's full pull.
        let h = try SyncHarness()
        let result = await h.run(SyncOptions(scope: .todayOnly))
        let expected: [RingCommand] = [.battery] + SettingKind.allCases.map { .settingsRead($0) }
            + [.activity(daysAgo: 0), .hrLog(day: today), .hrv(daysAgo: 0), .stress, .v2(.temperature), .battery]
        XCTAssertEqual(h.fake.commands, expected)
        XCTAssertNil(result.rows["sleep"])
        XCTAssertNil(result.rows["spo2"])
        XCTAssertEqual(result.rows["steps"], 3)
        XCTAssertEqual(result.rows["stress"], 48)
        XCTAssertNotNil(result.rows["temp"])
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertTrue(result.todaysStepsRead)
    }

    func testATodayAndYesterdaySyncAddsYesterdaysActivityOnly() async throws {
        // The first today-only sync of a new day also reads yesterday's steps (days_ago 1), so the
        // evening after the last sync is not missing. Only the activity request, already part of every
        // full pull: no other request of yesterday, and of the V2 frames only the temperature.
        let h = try SyncHarness()
        let result = await h.run(SyncOptions(scope: .todayAndYesterday))
        let expected: [RingCommand] = [.battery] + SettingKind.allCases.map { .settingsRead($0) }
            + [.activity(daysAgo: 0), .hrLog(day: today), .hrv(daysAgo: 0), .activity(daysAgo: 1), .stress,
               .v2(.temperature), .battery]
        XCTAssertEqual(h.fake.commands, expected)
        XCTAssertEqual(SyncPlan.historyCommands(scope: .todayAndYesterday, today: today),
                       [.activity(daysAgo: 0), .hrLog(day: today), .hrv(daysAgo: 0), .activity(daysAgo: 1), .stress,
                        .v2(.temperature)])
        XCTAssertEqual(h.statuses(result, .activity(daysAgo: 1)), [.complete])
        XCTAssertEqual(result.rows["steps"], 6)
        XCTAssertEqual(result.outcome, .complete)
    }

    func testAFailedYesterdaysRequestLeavesYesterdaysStepsUnread() async throws {
        // A today-and-yesterday sync after midnight: today's steps come in, yesterday's time out. Only
        // today's count as read, so the next sync asks for yesterday's again.
        let h = try SyncHarness()
        h.fake.script(.activity(daysAgo: 1), [])
        let result = await h.run(SyncOptions(scope: .todayAndYesterday))
        XCTAssertEqual(h.statuses(result, .activity(daysAgo: 1)), [.timedOut])
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertTrue(result.todaysStepsRead)
        XCTAssertFalse(result.yesterdaysStepsRead)
    }

    // MARK: Reading last night again

    /// A night as the ring sends it (§7.3) for today: from `startMinute` (23:00 unless given) to
    /// `endMinute`, in the stages given (code, minutes).
    private func nightFrame(startMinute: Int = 23 * 60, endMinute: Int, stages: [UInt8]) -> [UInt8] {
        let record: [UInt8] = [0, UInt8(4 + stages.count)] + SyntheticRing.le16(startMinute)
            + SyntheticRing.le16(endMinute) + stages
        return SyntheticRing.frame(type: BigDataType.sleep.rawValue, payload: [1] + record)
    }

    func testATodayOnlySyncAskedToReadLastNightAgainAlsoPullsSleepAndSpO2() async throws {
        // The morning's full pull came before the night was over (the person slept on). A later
        // today-only sync reads the night again: the V2 sleep and SpO2 requests, where the full pull
        // has them, before the temperature.
        let h = try SyncHarness()
        let options = SyncOptions(scope: .todayOnly, rereadNight: true)
        let result = await h.run(options)
        let expected: [RingCommand] = [.battery] + SettingKind.allCases.map { .settingsRead($0) }
            + [.activity(daysAgo: 0), .hrLog(day: today), .hrv(daysAgo: 0), .stress,
               .v2(.sleep), .v2(.spo2), .v2(.temperature), .battery]
        XCTAssertEqual(h.fake.commands, expected)
        XCTAssertEqual(SyncPlan.commands(options: options, today: today), expected)
        XCTAssertEqual(result.rows["sleep_sessions"], 1)
        XCTAssertEqual(result.rows["spo2"], 48)
        XCTAssertEqual(result.rows["steps"], 3)
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertTrue(result.reachedRing)
        XCTAssertEqual(result.nightsRead, 1)
        XCTAssertNotNil(try h.history.sleepRecord(for: today))
        // Nothing the full pull does not send too, and the two extra requests are the V2 frames the
        // guard knows byte for byte.
        let full = SyncPlan.commands(options: SyncOptions(scope: .full), today: today)
        for command in h.fake.commands { XCTAssertTrue(full.contains(command), "\(command)") }
        for type in [BigDataType.sleep, .spo2] {
            let writes = h.fake.writes.filter { $0.command == .v2(type) }
            XCTAssertEqual(writes.count, 1, "\(type)")
            XCTAssertTrue(writes.allSatisfy { PacketGuard.v2Frames.contains($0.bytes) }, "\(type)")
        }
    }

    func testWithoutBeingAskedATodayOnlySyncLeavesTheNightAlone() async throws {
        let h = try SyncHarness()
        let result = await h.run(SyncOptions(scope: .todayOnly))
        XCTAssertFalse(h.fake.commands.contains(.v2(.sleep)))
        XCTAssertFalse(h.fake.commands.contains(.v2(.spo2)))
        XCTAssertTrue(result.reachedRing)
        XCTAssertEqual(result.nightsRead, 0)
        XCTAssertFalse(SyncOptions().rereadNight)
        XCTAssertFalse(SyncOptions.stepsOnly(yesterday: true).rereadNight)
    }

    func testReadingTheNightAgainGoesWithYesterdaysStepsToo() async throws {
        let h = try SyncHarness()
        let result = await h.run(SyncOptions(scope: .todayAndYesterday, rereadNight: true))
        XCTAssertEqual(SyncPlan.historyCommands(scope: .todayAndYesterday, today: today, rereadNight: true),
                       [.activity(daysAgo: 0), .hrLog(day: today), .hrv(daysAgo: 0), .activity(daysAgo: 1), .stress,
                        .v2(.sleep), .v2(.spo2), .v2(.temperature)])
        XCTAssertEqual(h.fake.commands.filter(isHistory),
                       SyncPlan.historyCommands(scope: .todayAndYesterday, today: today, rereadNight: true))
        XCTAssertEqual(result.nightsRead, 1)
        XCTAssertTrue(result.yesterdaysStepsRead)
        XCTAssertEqual(result.outcome, .complete)
    }

    func testAFullPullAndAStepsOnlySyncAreTheSameWithOrWithoutIt() {
        // The full pull reads the night anyway, and a steps-only sync never does.
        XCTAssertEqual(SyncPlan.historyCommands(scope: .full, today: today, rereadNight: true),
                       SyncPlan.historyCommands(scope: .full, today: today))
        for yesterday in [false, true] {
            XCTAssertEqual(SyncPlan.historyCommands(scope: .steps(yesterday: yesterday), today: today, rereadNight: true),
                           SyncPlan.historyCommands(scope: .steps(yesterday: yesterday), today: today))
        }
        var steps = SyncOptions.stepsOnly(yesterday: false)
        steps.rereadNight = true
        XCTAssertEqual(SyncPlan.commands(options: steps, today: today), [.activity(daysAgo: 0)])
    }

    func testAFullPullSaysHowManyNightsItRead() async throws {
        let h = try SyncHarness()
        let result = await h.run()
        XCTAssertTrue(result.reachedRing)
        XCTAssertEqual(result.nightsRead, 1)
    }

    func testASleepReplyThatDoesNotComeReadNoNights() async throws {
        // The night is asked for again and the ring does not answer the sleep request. In a today-only
        // sync the night requests are extras: the rest is stored and the sync is complete all the same.
        // The SpO2 request, the other extra, is not sent to a ring that was silent on the first. No
        // night was read (the app counts the try, because the sync set out to read the night and
        // reached the ring).
        let h = try SyncHarness()
        h.fake.script(.v2(.sleep), [])
        let result = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(h.statuses(result, .v2(.sleep)), [.timedOut])
        XCTAssertEqual(h.statuses(result, .v2(.spo2)), [])
        XCTAssertFalse(h.fake.commands.contains(.v2(.spo2)))
        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.complete])
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertNil(result.failure)
        XCTAssertEqual(try h.runs().map(\.status), ["ok"])
        XCTAssertEqual(result.steps.filter(\.extra).map(\.command), [.v2(.sleep)])
        XCTAssertTrue(result.reachedRing)
        XCTAssertEqual(result.nightsRead, 0)
        XCTAssertNil(result.rows["spo2"])
        XCTAssertNil(try h.history.sleepRecord(for: today))
        // The morning's full pull needs the same request: unanswered there, it leaves that sync partial,
        // and the SpO2 request, which the full pull needs too, is sent all the same.
        let morning = try SyncHarness()
        morning.fake.script(.v2(.sleep), [])
        let pull = await morning.run()
        XCTAssertEqual(pull.outcome, .partial)
        XCTAssertEqual(pull.failure, .incomplete(failedRequests: 1))
        XCTAssertTrue(pull.steps.allSatisfy { !$0.extra })
        XCTAssertEqual(pull.nightsRead, 0)
        XCTAssertEqual(morning.statuses(pull, .v2(.spo2)), [.complete])
        XCTAssertEqual(pull.rows["spo2"], 48)
    }

    func testOnlyTheNightRequestsOfATodayOnlySyncAreExtras() async throws {
        XCTAssertEqual(SyncPlan.extraCommands(scope: .todayOnly, rereadNight: true), [.v2(.sleep), .v2(.spo2)])
        XCTAssertEqual(SyncPlan.extraCommands(scope: .todayAndYesterday, rereadNight: true), [.v2(.sleep), .v2(.spo2)])
        // The full pull needs them, a steps-only sync never sends them, and without the re-read there
        // are none.
        XCTAssertEqual(SyncPlan.extraCommands(scope: .full, rereadNight: true), [])
        XCTAssertEqual(SyncPlan.extraCommands(scope: .full, rereadNight: false), [])
        for yesterday in [false, true] {
            XCTAssertEqual(SyncPlan.extraCommands(scope: .steps(yesterday: yesterday), rereadNight: true), [])
        }
        XCTAssertEqual(SyncPlan.extraCommands(scope: .todayOnly, rereadNight: false), [])
        XCTAssertEqual(SyncPlan.extraCommands(scope: .todayAndYesterday, rereadNight: false), [])
        // Every extra is a request the sync sends, and a healthy sync marks exactly those two.
        for scope in [SyncScope.todayOnly, .todayAndYesterday] {
            let history = SyncPlan.historyCommands(scope: scope, today: today, rereadNight: true)
            for extra in SyncPlan.extraCommands(scope: scope, rereadNight: true) {
                XCTAssertTrue(history.contains(extra), "\(extra)")
            }
            let h = try SyncHarness()
            let result = await h.run(SyncOptions(scope: scope, rereadNight: true))
            XCTAssertEqual(result.outcome, .complete)
            XCTAssertEqual(result.steps.filter(\.extra).map(\.command), [.v2(.sleep), .v2(.spo2)])
        }
        // No step of a full pull, or of a today-only sync that leaves the night alone, is an extra.
        for options in [SyncOptions(), SyncOptions(scope: .todayOnly), SyncOptions(scope: .full, rereadNight: true)] {
            let h = try SyncHarness()
            let result = await h.run(options)
            XCTAssertTrue(result.steps.allSatisfy { !$0.extra })
        }
    }

    func testASleepReplyCorruptOnceAndThenWholeCountsAsRead() async throws {
        let h = try SyncHarness()
        let corrupt = SyntheticRing.corrupted(SyntheticRing.sleepFrame())
        h.fake.script(.v2(.sleep), SyntheticRing.chunks(corrupt).map { .bigData($0) })
        let result = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(h.statuses(result, .v2(.sleep)), [.corruptFrameRetried, .complete])
        XCTAssertEqual(result.nightsRead, 1)
        // Corrupt both times: no night read.
        let again = try SyncHarness()
        again.fake.script(.v2(.sleep), SyntheticRing.chunks(corrupt).map { .bigData($0) })
        again.fake.script(.v2(.sleep), SyntheticRing.chunks(corrupt).map { .bigData($0) })
        let twice = await again.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(again.statuses(twice, .v2(.sleep)), [.corruptFrameRetried, .corruptFrame])
        XCTAssertTrue(twice.reachedRing)
        XCTAssertEqual(twice.nightsRead, 0)
        XCTAssertNil(try again.history.sleepRecord(for: today))
        // The request is an extra of this sync, so the sync is complete all the same, and both steps
        // (the first try and the retry) are marked as extras.
        XCTAssertEqual(twice.outcome, .complete)
        XCTAssertEqual(twice.steps.filter(\.extra).map(\.command), [.v2(.sleep), .v2(.sleep), .v2(.spo2)])
        // In the full pull, which needs it, the same reply leaves the sync partial.
        let morning = try SyncHarness()
        morning.fake.script(.v2(.sleep), SyntheticRing.chunks(corrupt).map { .bigData($0) })
        morning.fake.script(.v2(.sleep), SyntheticRing.chunks(corrupt).map { .bigData($0) })
        let pull = await morning.run()
        XCTAssertEqual(pull.outcome, .partial)
        XCTAssertEqual(pull.failure, .incomplete(failedRequests: 1))
    }

    func testASyncThatEndsBeforeTheSleepRequestReachedTheRingAndReadNoNights() async throws {
        // The link drops during an earlier request. The ring was reached, so the app counts a sync that
        // set out to read the night as a try, and does not start the next one at once.
        let h = try SyncHarness()
        h.fake.script(.hrLog(day: today), [.disconnect("link lost")])
        let result = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertFalse(h.fake.commands.contains(.v2(.sleep)))
        XCTAssertTrue(result.reachedRing)
        XCTAssertEqual(result.nightsRead, 0)
        XCTAssertTrue(result.todaysStepsRead, "the steps came first and are kept")
    }

    func testARingThatIsNotFoundWasNotReached() async throws {
        // Nothing was sent, so this is no try at reading the night: it costs the ring nothing.
        let h = try SyncHarness()
        h.fake.connectError = .ringNotFound
        let result = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(result.failure, .connect(.ringNotFound))
        XCTAssertFalse(result.reachedRing)
        XCTAssertEqual(result.nightsRead, 0)
        XCTAssertTrue(h.fake.commands.isEmpty)
    }

    func testTheNightReadAgainReplacesTheNightThatWasCutShort() async throws {
        // 07:40: the morning's full pull, while the person still sleeps. The ring's night so far runs
        // from 23:00 to 07:30. Later the person is up, and a today-only sync reads the night again: the
        // ring now has it from 23:05 to 09:00, in other stages, and that whole night takes the place of
        // the short one.
        let h = try SyncHarness()
        let short: [UInt8] = [0x02, 120, 0x03, 90, 0x04, 60, 0x02, 150, 0x05, 60, 0x02, 30]
        h.fake.script(.v2(.sleep), SyntheticRing.chunks(nightFrame(endMinute: 7 * 60 + 30, stages: short)).map { .bigData($0) })
        let morning = await h.run()
        XCTAssertEqual(morning.outcome, .complete)
        let cut = try XCTUnwrap(try h.history.sleepRecord(for: today))
        XCTAssertEqual(cut.end.iso, "\(today.iso)T07:30")
        XCTAssertEqual(cut.lengthMinutes, 510)
        XCTAssertEqual(cut.stages.count, 6)

        let whole: [UInt8] = [0x02, 100, 0x03, 95, 0x04, 70, 0x02, 200, 0x05, 130]
        h.fake.script(.v2(.sleep), SyntheticRing.chunks(nightFrame(startMinute: 23 * 60 + 5, endMinute: 9 * 60,
                                                                   stages: whole)).map { .bigData($0) })
        let later = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(later.outcome, .complete)
        XCTAssertEqual(later.nightsRead, 1)
        let night = try XCTUnwrap(try h.history.sleepRecord(for: today))
        XCTAssertNotEqual(night.start, cut.start)
        XCTAssertEqual(night.end.iso, "\(today.iso)T09:00")
        XCTAssertEqual(night.lengthMinutes, 595)
        XCTAssertEqual(night.stages.map(\.minutes), [100, 95, 70, 200, 130])
        // One night for the day, not two: the short one is gone, and so are its stages.
        let connection = h.history.database.connection
        XCTAssertEqual(try connection.scalar("SELECT COUNT(*) FROM sleep_sessions")?.int, 1)
        XCTAssertEqual(try connection.scalar("SELECT COUNT(DISTINCT session) FROM sleep_stages")?.int, 1)
        XCTAssertEqual(try connection.scalar("SELECT COUNT(*) FROM sleep_stages")?.int, 5)
        // Both raw replies are kept, as every reply is.
        XCTAssertEqual(try h.rawCount(label: "big:sleep"), 4)
    }

    func testAnEmptyReplyNeverTakesAStoredNightAway() async throws {
        // The night is in. A later read brings a whole reply with no nights in it: nothing is stored
        // from it, so the night stays as it was, and the reply does not count as a read of nights.
        let h = try SyncHarness()
        let morning = await h.run()
        XCTAssertEqual(morning.nightsRead, 1)
        let before = try XCTUnwrap(try h.history.sleepRecord(for: today))

        h.fake.script(.v2(.sleep), SyntheticRing.chunks(SyntheticRing.emptyFrame(.sleep)).map { .bigData($0) })
        let later = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(h.statuses(later, .v2(.sleep)), [.complete])
        XCTAssertEqual(later.outcome, .complete)
        XCTAssertEqual(later.nightsRead, 0)
        XCTAssertEqual(try h.history.sleepRecord(for: today), before)
    }

    func testANightTheRingDidNotHaveYetComesInWhenItIsReadAgain() async throws {
        // The other way a ring may answer mid-sleep: no night at all for today. The read that follows
        // brings it.
        let h = try SyncHarness()
        h.fake.script(.v2(.sleep), SyntheticRing.chunks(SyntheticRing.emptyFrame(.sleep)).map { .bigData($0) })
        let morning = await h.run()
        XCTAssertEqual(morning.outcome, .complete, "an empty reply is still a whole reply")
        XCTAssertEqual(morning.nightsRead, 0)
        XCTAssertNil(try h.history.sleepRecord(for: today))

        let later = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(later.nightsRead, 1)
        XCTAssertNotNil(try h.history.sleepRecord(for: today))
    }

    func testReadingTheNightAgainNeverSetsTheClockByItself() async throws {
        // The phone's build is owner for the clock set alone. A today-only sync that is due to set the
        // clock sets it after its history came in whole, with the night read again or not...
        let fine = try SyncHarness(build: .owner, marker: .owner, settingsWrites: false)
        let set = await fine.run(SyncOptions(scope: .todayOnly, setClock: true, rereadNight: true))
        XCTAssertEqual(set.outcome, .complete)
        XCTAssertNotNil(set.clockSetTo)
        XCTAssertEqual(fine.fake.commands.filter(isSetTime).count, 1)
        // ...and not when the sleep request it added got no answer: not every reply that was asked for
        // is in, so the guard refuses the clock and nothing is written. The sync itself is complete (the
        // sleep request is an extra of it), and the next whole sync sets the clock.
        let h = try SyncHarness(build: .owner, marker: .owner, settingsWrites: false)
        h.fake.script(.v2(.sleep), [])
        let result = await h.run(SyncOptions(scope: .todayOnly, setClock: true, rereadNight: true))
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertFalse(h.fake.commands.contains(where: isSetTime))
        XCTAssertNil(h.fake.clockSetTo)
        XCTAssertNil(result.clockSetTo)
        XCTAssertEqual(result.refusals.first?.refusal.kind, .needsHistoryFirst)
        // No setting is written either way.
        for harness in [fine, h] {
            XCTAssertFalse(harness.fake.commands.contains { if case .settingsWrite = $0 { return true }; return false })
        }
    }

    func testARingSilentOnTheSleepRequestIsNotAskedForSpO2AndTheSyncGoesOn() async throws {
        // Reading the night again puts the sleep and SpO2 requests into a today-only sync as extras. A
        // ring that is silent on the sleep request does not end the sync, and it is not sent the SpO2
        // request: that would most likely be one more wait for nothing. The temperature and the closing
        // battery read still come, and the sync is complete, as it would have been without the night
        // requests. It reached the ring and read no nights, so the app counts one try.
        let h = try SyncHarness()
        h.fake.script(.v2(.sleep), [])
        h.fake.script(.v2(.spo2), [])   // stays unused: the request is not sent
        let result = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertNil(result.failure)
        XCTAssertEqual(h.statuses(result, .v2(.sleep)), [.timedOut])
        XCTAssertEqual(h.statuses(result, .v2(.spo2)), [])
        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.complete])
        XCTAssertEqual(h.statuses(result, .battery), [.complete, .complete])
        XCTAssertEqual(Array(h.fake.commands.suffix(4)), [.stress, .v2(.sleep), .v2(.temperature), .battery])
        XCTAssertFalse(h.fake.commands.contains(.v2(.spo2)))
        XCTAssertEqual(result.steps.filter(\.extra).map(\.command), [.v2(.sleep)])
        XCTAssertTrue(result.reachedRing)
        XCTAssertEqual(result.nightsRead, 0)
        XCTAssertTrue(result.todaysStepsRead)
        XCTAssertEqual(try h.runs().map(\.status), ["ok"])
        // The request that was not sent is not left open in the progress either. The report to look at
        // is the one before the last: the last, "finished", is 1 whatever was planned.
        XCTAssertEqual(h.progress.all.last?.stage, .finished(.complete))
        XCTAssertEqual(h.progress.all.last?.plannedRequests, result.steps.count)
        XCTAssertEqual(h.progress.all.last { $0.stage == .disconnecting }?.fractionComplete, 1)
        // The day's data is what a today-only sync that leaves the night alone stores from the same
        // ring. The silent ring cost the sync one wait and no more: the time to give up on a first
        // reply, and the settle time after it.
        let plain = try SyncHarness()
        let other = await plain.run(SyncOptions(scope: .todayOnly))
        XCTAssertEqual(other.outcome, .complete)
        XCTAssertEqual(result.rows, other.rows)
        XCTAssertEqual(result.duration - other.duration,
                       SyncFixture.timeouts.firstReply + SyncFixture.timeouts.settle)
        // The same holds for a sync that also reads yesterday's steps.
        let both = try SyncHarness()
        both.fake.script(.v2(.sleep), [])
        let withYesterday = await both.run(SyncOptions(scope: .todayAndYesterday, rereadNight: true))
        XCTAssertEqual(both.statuses(withYesterday, .v2(.sleep)), [.timedOut])
        XCTAssertFalse(both.fake.commands.contains(.v2(.spo2)))
        XCTAssertEqual(withYesterday.steps.filter(\.extra).map(\.command), [.v2(.sleep)])
        XCTAssertTrue(withYesterday.yesterdaysStepsRead)
        XCTAssertEqual(withYesterday.outcome, .complete)
        let plainBoth = try SyncHarness()
        let otherBoth = await plainBoth.run(SyncOptions(scope: .todayAndYesterday))
        XCTAssertEqual(otherBoth.outcome, .complete)
        XCTAssertEqual(withYesterday.rows, otherBoth.rows)
        XCTAssertEqual(withYesterday.duration - otherBoth.duration,
                       SyncFixture.timeouts.firstReply + SyncFixture.timeouts.settle)
        // In the morning's full pull the two requests are needed: both are sent, and two silent requests
        // in a row end it there, as they always did.
        let morning = try SyncHarness()
        morning.fake.script(.v2(.sleep), [])
        morning.fake.script(.v2(.spo2), [])
        let pull = await morning.run()
        XCTAssertEqual(pull.outcome, .failed)
        XCTAssertEqual(pull.failure, .ringStoppedAnswering)
        XCTAssertEqual(morning.fake.commands.last, .v2(.spo2))
    }

    func testOnlyASilentSleepRequestKeepsTheSpO2RequestBack() async throws {
        // The SpO2 request is left out only after a sleep request the ring was silent on. A sleep reply
        // that came in whole, that held no nights, that began and then stopped, or that was corrupt both
        // times shows the ring is there, and the SpO2 request follows.
        let whole = SyntheticRing.chunks(SyntheticRing.sleepFrame())
        let corrupt = SyntheticRing.chunks(SyntheticRing.corrupted(SyntheticRing.sleepFrame()))
            .map { FakeRing.Reply.bigData($0) }
        let empty = SyntheticRing.chunks(SyntheticRing.emptyFrame(.sleep)).map { FakeRing.Reply.bigData($0) }
        let answers: [(name: String, scripts: [[FakeRing.Reply]], statuses: [SyncStepStatus])] = [
            ("whole", [], [.complete]),
            ("no nights", [empty], [.complete]),
            ("cut", [[.bigData(whole[0])]], [.stalled]),
            ("corrupt twice", [corrupt, corrupt], [.corruptFrameRetried, .corruptFrame]),
        ]
        for answer in answers {
            let h = try SyncHarness()
            for script in answer.scripts { h.fake.script(.v2(.sleep), script) }
            let result = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))
            XCTAssertEqual(h.statuses(result, .v2(.sleep)), answer.statuses, answer.name)
            XCTAssertEqual(h.statuses(result, .v2(.spo2)), [.complete], answer.name)
            XCTAssertEqual(result.rows["spo2"], 48, answer.name)
            XCTAssertEqual(result.outcome, .complete, answer.name)
        }
        // A sleep reply that was corrupt and, asked for once more, did not come at all: the ring went
        // silent on the request, so the SpO2 request is not sent.
        let h = try SyncHarness()
        h.fake.script(.v2(.sleep), corrupt)
        h.fake.script(.v2(.sleep), [])
        let result = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(h.statuses(result, .v2(.sleep)), [.corruptFrameRetried, .timedOut])
        XCTAssertFalse(h.fake.commands.contains(.v2(.spo2)))
        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.complete])
        XCTAssertEqual(result.outcome, .complete)
        // The SpO2 request is the last of the extras: silent, it keeps nothing back, and the sync is
        // complete with the night read.
        let last = try SyncHarness()
        last.fake.script(.v2(.spo2), [])
        let spo2 = await last.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(last.statuses(spo2, .v2(.sleep)), [.complete])
        XCTAssertEqual(last.statuses(spo2, .v2(.spo2)), [.timedOut])
        XCTAssertEqual(last.statuses(spo2, .v2(.temperature)), [.complete])
        XCTAssertEqual(spo2.nightsRead, 1)
        XCTAssertEqual(spo2.outcome, .complete)
        // A request the sync needs never keeps an extra back: after a silent stress request the night is
        // still asked for.
        let needed = try SyncHarness()
        needed.fake.script(.stress, [])
        let stress = await needed.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(needed.statuses(stress, .v2(.sleep)), [.complete])
        XCTAssertEqual(needed.statuses(stress, .v2(.spo2)), [.complete])
        XCTAssertEqual(stress.nightsRead, 1)
        XCTAssertEqual(stress.failure, .incomplete(failedRequests: 1))
    }

    func testANightReplyThatComesAfterItsRequestGaveUpIsStoredWithTheTemperature() async throws {
        // The sleep reply comes so late that its request has given up and settled, and the SpO2 request
        // was left out. It arrives while the temperature request waits, the first V2 request this sync
        // needs. It is stored in the temperature reply's batch and decoded as sleep (by its type byte),
        // and it neither ends nor fails the temperature wait: the temperature frames do. The step for
        // the sleep request stays timed out, so the sync reports no night read although one is stored;
        // the app then counts a try that read nothing, and reads the night once more.
        let h = try SyncHarness()
        let pause = SyncFixture.timeouts.firstReply + SyncFixture.timeouts.settle + .milliseconds(300)
        let sleepChunks = SyntheticRing.chunks(SyntheticRing.sleepFrame())
        h.fake.script(.v2(.sleep), [.pause(pause)] + sleepChunks.map { .bigData($0) })
        let result = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))

        XCTAssertEqual(h.statuses(result, .v2(.sleep)), [.timedOut])
        XCTAssertFalse(h.fake.commands.contains(.v2(.spo2)))
        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.complete])
        XCTAssertEqual(try h.rawCount(label: "big:sleep"), 0)
        XCTAssertEqual(try h.rawCount(label: "big:temp"), sleepChunks.count + SyntheticRing.temperatureFrames().count)
        XCTAssertEqual(result.rows["temp"], SyncFixture.fullRows["temp"])
        XCTAssertEqual(result.rows["sleep_sessions"], 1)
        XCTAssertNotNil(try h.history.sleepRecord(for: today))
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertEqual(result.nightsRead, 0)

        // The same late reply with a ring that is silent on the temperature request itself: the sleep
        // chunks are kept in that request's batch all the same, and the night is decoded. They do not
        // pass for a temperature reply: that request ends stalled, and the sync is partial, as it is
        // whenever the temperature does not come.
        let quiet = try SyncHarness()
        quiet.fake.script(.v2(.sleep), [.pause(pause)] + sleepChunks.map { .bigData($0) })
        quiet.fake.script(.v2(.temperature), [])
        let partial = await quiet.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(quiet.statuses(partial, .v2(.sleep)), [.timedOut])
        XCTAssertEqual(quiet.statuses(partial, .v2(.temperature)), [.stalled])
        XCTAssertEqual(try quiet.rawCount(label: "big:temp"), sleepChunks.count)
        XCTAssertEqual(partial.rows["sleep_sessions"], 1)
        XCTAssertEqual(partial.rows["temp"] ?? 0, 0)
        XCTAssertNotNil(try quiet.history.sleepRecord(for: today))
        XCTAssertEqual(partial.nightsRead, 0)
        XCTAssertEqual(quiet.statuses(partial, .battery), [.complete, .complete])
        XCTAssertEqual(partial.outcome, .partial)
        XCTAssertEqual(partial.failure, .incomplete(failedRequests: 1))
    }

    func testANightReplyThatComesWhenNoV2RequestWaitsAnyMoreIsNotKept() async throws {
        // Chunks of a V2 reply are kept only while a V2 request waits. Here the sleep reply comes later
        // still: its own request and the temperature request have both given up and settled (the
        // scripted ring answers in order, so its temperature frames come after the sleep reply), and
        // the closing battery read is waiting. That is a UART request, so the chunks are dropped: not
        // stored, not decoded and not counted. The sync reports no night read, as it does for every
        // sleep reply that came late, and the ring still has the night for the next read.
        let h = try SyncHarness()
        let giveUp = SyncFixture.timeouts.firstReply + SyncFixture.timeouts.settle
        let sleepChunks = SyntheticRing.chunks(SyntheticRing.sleepFrame())
        let late: [FakeRing.Reply] = [.pause(giveUp + giveUp + .milliseconds(300))]
            + sleepChunks.map { .bigData($0) }
        h.fake.script(.v2(.sleep), late)
        let result = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))

        XCTAssertEqual(h.statuses(result, .v2(.sleep)), [.timedOut])
        XCTAssertFalse(h.fake.commands.contains(.v2(.spo2)))
        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.timedOut])
        XCTAssertEqual(h.statuses(result, .battery), [.complete, .complete])
        // The battery read that was waiting did not take them into its own reply either.
        XCTAssertEqual(result.steps.last { $0.command == .battery }?.packets, 1)
        XCTAssertEqual(try h.rawCount(label: "big:sleep"), 0)
        XCTAssertEqual(try h.rawCount(label: "big:temp"), 0)
        XCTAssertEqual(result.rows["sleep_sessions"] ?? 0, 0)
        XCTAssertEqual(result.rows["temp"] ?? 0, 0)
        XCTAssertNil(try h.history.sleepRecord(for: today))
        XCTAssertEqual(result.nightsRead, 0)
        // Only the ring's own notice at connect is counted, as in every sync here, and no bad packet.
        XCTAssertEqual(result.unsolicitedPackets, 1)
        XCTAssertEqual(result.badPackets, 0)
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertEqual(result.failure, .incomplete(failedRequests: 1))
        // The chunks did reach the phone during the sync: the closing battery reply came after them
        // and after the temperature frames behind them, so this sync took that much longer than one
        // with a ring that never sends either.
        let never = try SyncHarness()
        never.fake.script(.v2(.sleep), [])
        never.fake.script(.v2(.temperature), [])
        let silent = await never.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(silent.outcome, .partial)
        XCTAssertEqual(result.rows, silent.rows)
        // Nor are they stored raw under any label: the two runs hold the same raw rows.
        let stored = try h.history.database.rawPackets()
        let storedSilent = try never.history.database.rawPackets()
        XCTAssertFalse(stored.isEmpty)
        XCTAssertEqual(stored.map(\.label), storedSilent.map(\.label))
        XCTAssertEqual(stored.map(\.hex), storedSilent.map(\.hex))
        let behind = sleepChunks.count + SyntheticRing.temperatureFrames().count
        XCTAssertEqual(result.duration - silent.duration, Duration.milliseconds(300) + h.fake.gap * behind)
    }

    func testANightReplyCutInTwoByTheEndOfTheSettleTimeIsStoredInTwoBatchesAndNotDecoded() async throws {
        // The sleep reply's first chunk comes just before its request's settle time ends, the second
        // just after. The first is stored with the sleep request. The ring did answer, so the SpO2
        // request follows, and the second chunk is stored with that one. Each batch is put together on
        // its own, so the night is decoded from neither, and the sync reports no night read. The SpO2
        // reply behind the stray chunk is decoded as it is without one.
        let h = try SyncHarness()
        let sleepChunks = SyntheticRing.chunks(SyntheticRing.sleepFrame())
        XCTAssertEqual(sleepChunks.count, 2)
        // The first chunk arrives one `gap` after the pause: 10 ms before the settle time ends, and the
        // second one `gap` later, 10 ms after it.
        let giveUp = SyncFixture.timeouts.firstReply + SyncFixture.timeouts.settle
        let late: [FakeRing.Reply] = [.pause(giveUp - h.fake.gap - .milliseconds(10))]
            + sleepChunks.map { .bigData($0) }
        h.fake.script(.v2(.sleep), late)
        let result = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))

        XCTAssertEqual(h.statuses(result, .v2(.sleep)), [.timedOut])
        XCTAssertEqual(result.steps.first { $0.command == .v2(.sleep) }?.packets, 1)
        XCTAssertEqual(h.statuses(result, .v2(.spo2)), [.complete])
        XCTAssertEqual(try h.rawBatches(label: "big:sleep"), [[sleepChunks[0]]])
        let spo2Chunks = SyntheticRing.chunks(SyntheticRing.spo2Frame())
        XCTAssertEqual(try h.rawBatches(label: "big:spo2"), [[sleepChunks[1]] + spo2Chunks])
        XCTAssertEqual(result.rows["sleep_sessions"] ?? 0, 0)
        XCTAssertNil(try h.history.sleepRecord(for: today))
        XCTAssertEqual(result.rows["spo2"], 48)
        XCTAssertEqual(result.nightsRead, 0)
        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.complete])
        XCTAssertEqual(result.outcome, .complete)
        // Whole in one batch, the same two chunks are a night: that is the sleep reply of a sync
        // whose ring answers in time.
        let whole = try SyncHarness()
        let inTime = await whole.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(try whole.rawBatches(label: "big:sleep"), [sleepChunks])
        XCTAssertEqual(inTime.nightsRead, 1)
        XCTAssertEqual(inTime.rows["spo2"], result.rows["spo2"])
    }

    func testASleepReplyThatComesJustAfterItsRequestGaveUpIsStoredAndCountsNoNight() async throws {
        // The sleep reply starts after the first-reply limit, inside the settle time. Its chunks are
        // stored with the sleep request, and the night is decoded and kept. The step stays timed out,
        // so the sync reports no night read: the app counts a try that read nothing, and reads the night
        // once more. The ring did answer, so the SpO2 request follows.
        let h = try SyncHarness()
        let sleepChunks = SyntheticRing.chunks(SyntheticRing.sleepFrame())
        let late: [FakeRing.Reply] = [.pause(SyncFixture.timeouts.firstReply + .milliseconds(300))]
            + sleepChunks.map { .bigData($0) }
        h.fake.script(.v2(.sleep), late)
        let result = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))

        XCTAssertEqual(h.statuses(result, .v2(.sleep)), [.timedOut])
        XCTAssertEqual(result.steps.first { $0.command == .v2(.sleep) }?.packets, sleepChunks.count)
        XCTAssertEqual(try h.rawCount(label: "big:sleep"), sleepChunks.count)
        XCTAssertEqual(result.rows["sleep_sessions"], 1)
        XCTAssertNotNil(try h.history.sleepRecord(for: today))
        XCTAssertEqual(result.nightsRead, 0)
        XCTAssertEqual(h.statuses(result, .v2(.spo2)), [.complete])
        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.complete])
        XCTAssertEqual(result.outcome, .complete)
    }

    /// A today-only sync against a ring that stays silent on `silent`, with the night read again or
    /// not. The closing battery read is the second one, so `closingBattery` scripts the first as healthy.
    private func todayOnly(rereadNight: Bool, silent: [RingCommand],
                           closingBattery: Bool = false) async throws -> (SyncResult, SyncHarness) {
        let h = try SyncHarness()
        for command in silent { h.fake.script(command, []) }
        if closingBattery {
            h.fake.script(.battery, [.uart(SyntheticRing.battery(BatteryStatus(percent: 76, charging: false)))])
            h.fake.script(.battery, [])
        }
        return (await h.run(SyncOptions(scope: .todayOnly, rereadNight: rereadNight)), h)
    }

    func testSilentNightRequestsNeverEndASyncThatWouldHaveGoneOnWithoutThem() async throws {
        // A silent extra is left out of the count of silent requests in a row: it neither adds to it nor
        // breaks it. So with the night read again, each of these syncs ends as the same sync ends
        // without it (where the night requests are never sent). The ring is scripted silent on both
        // night requests; with the night read again only the sleep request reaches it, because the SpO2
        // request is not sent after a silent sleep request.
        let night: [RingCommand] = [.v2(.sleep), .v2(.spo2)]

        // The temperature is silent too: one request the sync needs is missing, and the sync goes on to
        // the battery. Partial, with one request counted, not three.
        for reread in [true, false] {
            let (result, h) = try await todayOnly(rereadNight: reread, silent: night + [.v2(.temperature)])
            XCTAssertEqual(result.outcome, .partial, "\(reread)")
            XCTAssertEqual(result.failure, .incomplete(failedRequests: 1), "\(reread)")
            XCTAssertEqual(h.fake.commands.last, .battery, "\(reread)")
            XCTAssertEqual(h.statuses(result, .battery), [.complete, .complete], "\(reread)")
        }
        // The temperature and the closing battery read are both silent: the ring stopped answering.
        for reread in [true, false] {
            let (result, h) = try await todayOnly(rereadNight: reread, silent: night + [.v2(.temperature)],
                                                  closingBattery: true)
            XCTAssertEqual(result.outcome, .failed, "\(reread)")
            XCTAssertEqual(result.failure, .ringStoppedAnswering, "\(reread)")
            XCTAssertEqual(h.fake.commands.last, .battery, "\(reread)")
        }
        // Stress, then the temperature: the silent sleep request in between does not break the row, so
        // the sync ends at the temperature either way. The sleep request is sent after the silent stress
        // request (only a silent extra keeps an extra back), and the SpO2 request after it is not.
        for reread in [true, false] {
            let (result, h) = try await todayOnly(rereadNight: reread, silent: [.stress] + night + [.v2(.temperature)])
            XCTAssertEqual(result.failure, .ringStoppedAnswering, "\(reread)")
            XCTAssertEqual(h.fake.commands.last, .v2(.temperature), "\(reread)")
            XCTAssertEqual(h.fake.commands.contains(.v2(.sleep)), reread)
            XCTAssertFalse(h.fake.commands.contains(.v2(.spo2)), "\(reread)")
        }
        // Stress alone is silent and the sleep request is not answered either: only stress is counted.
        let (stress, _) = try await todayOnly(rereadNight: true, silent: [.stress] + night)
        XCTAssertEqual(stress.outcome, .partial)
        XCTAssertEqual(stress.failure, .incomplete(failedRequests: 1))
        // A night request that is answered shows the ring is there, like any answered request: stress
        // and the temperature are then two silent requests, but not in a row.
        let (answered, h) = try await todayOnly(rereadNight: true, silent: [.stress, .v2(.temperature)])
        XCTAssertEqual(answered.outcome, .partial)
        XCTAssertEqual(answered.failure, .incomplete(failedRequests: 2))
        XCTAssertEqual(answered.nightsRead, 1)
        XCTAssertEqual(h.fake.commands.last, .battery)
        // So does one whose reply began and then stopped: packets came, so the ring is there. Stress and
        // the temperature are again not in a row, although the SpO2 request between them was silent.
        let stalled = try SyncHarness()
        for command in [RingCommand.stress, .v2(.spo2), .v2(.temperature)] { stalled.fake.script(command, []) }
        let firstChunk = SyntheticRing.chunks(SyntheticRing.sleepFrame())[0]
        stalled.fake.script(.v2(.sleep), [.bigData(firstChunk)])
        let cut = await stalled.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(stalled.statuses(cut, .v2(.sleep)), [.stalled])
        XCTAssertEqual(stalled.statuses(cut, .v2(.spo2)), [.timedOut])
        XCTAssertEqual(cut.outcome, .partial)
        XCTAssertEqual(cut.failure, .incomplete(failedRequests: 2))
        XCTAssertEqual(cut.nightsRead, 0)
        XCTAssertEqual(stalled.fake.commands.last, .battery)
    }

    func testALinkThatDropsDuringANightRequestStillEndsTheSync() async throws {
        // An extra cannot hide a lost link: the sync ends there, like any sync whose link drops.
        let h = try SyncHarness()
        h.fake.script(.v2(.sleep), [.disconnect("link lost")])
        let result = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(result.failure, .disconnected("link lost"))
        XCTAssertEqual(h.statuses(result, .v2(.sleep)), [.interrupted])
        XCTAssertEqual(result.steps.last?.extra, true)
        XCTAssertEqual(h.fake.commands.last, .v2(.sleep))
        XCTAssertTrue(result.reachedRing)
        XCTAssertEqual(result.nightsRead, 0)
        XCTAssertTrue(result.todaysStepsRead, "what came before is kept")
    }

    func testANightReadAgainWithTheSameStartReplacesItsStagesToo() async throws {
        // The usual lie-in: the night began at 23:00 both times. At 07:40 the ring had it to 07:30;
        // read again later it runs to 09:00, with the same start and other stages. One night is stored,
        // with the second reply's stages and none of the first's.
        let h = try SyncHarness()
        let short: [UInt8] = [0x02, 120, 0x03, 90, 0x04, 60, 0x02, 150, 0x05, 60, 0x02, 30]
        h.fake.script(.v2(.sleep), SyntheticRing.chunks(nightFrame(endMinute: 7 * 60 + 30, stages: short)).map { .bigData($0) })
        let morning = await h.run()
        XCTAssertEqual(morning.outcome, .complete)
        let cut = try XCTUnwrap(try h.history.sleepRecord(for: today))
        XCTAssertEqual(cut.lengthMinutes, 510)
        XCTAssertEqual(cut.stages.count, 6)

        let whole: [UInt8] = [0x02, 100, 0x03, 95, 0x04, 70, 0x02, 205, 0x05, 130]
        h.fake.script(.v2(.sleep), SyntheticRing.chunks(nightFrame(endMinute: 9 * 60, stages: whole)).map { .bigData($0) })
        let later = await h.run(SyncOptions(scope: .todayOnly, rereadNight: true))
        XCTAssertEqual(later.outcome, .complete)
        XCTAssertEqual(later.nightsRead, 1)
        let night = try XCTUnwrap(try h.history.sleepRecord(for: today))
        XCTAssertEqual(night.start, cut.start)
        XCTAssertEqual(night.end.iso, "\(today.iso)T09:00")
        XCTAssertEqual(night.lengthMinutes, 600)
        XCTAssertEqual(night.stages.map(\.minutes), [100, 95, 70, 205, 130])
        XCTAssertEqual(night.stages.map(\.minutes).reduce(0, +), night.lengthMinutes)
        let connection = h.history.database.connection
        XCTAssertEqual(try connection.scalar("SELECT COUNT(*) FROM sleep_sessions")?.int, 1)
        XCTAssertEqual(try connection.scalar("SELECT COUNT(DISTINCT session) FROM sleep_stages")?.int, 1)
        XCTAssertEqual(try connection.scalar("SELECT COUNT(*) FROM sleep_stages")?.int, 5)
    }

    func testAStepsOnlySyncSendsTodaysActivityRequestAndNothingElse() async throws {
        // Opening the app between the automatic syncs: only activity 43 with days_ago 0. No battery,
        // no settings, no heart rate, HRV or stress, no V2 frames, no clock.
        let h = try SyncHarness()
        let options = SyncOptions.stepsOnly(yesterday: false)
        XCTAssertFalse(options.readBattery)
        XCTAssertFalse(options.readSettings)
        XCTAssertFalse(options.setClock)
        XCTAssertFalse(options.liveOpen)
        XCTAssertTrue(options.scope.isStepsOnly)
        XCTAssertEqual(SyncPlan.commands(options: options, today: today), [.activity(daysAgo: 0)])
        let result = await h.run(options)
        XCTAssertEqual(h.fake.commands, [.activity(daysAgo: 0)])
        XCTAssertFalse(h.fake.writes.isEmpty)
        for write in h.fake.writes {
            XCTAssertEqual(write.bytes.first, RingCommandID.activity, "\(write.command)")
        }
        XCTAssertEqual(result.rows, ["steps": 3])
        XCTAssertNil(result.battery)
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertTrue(result.todaysStepsRead)
        XCTAssertFalse(result.yesterdaysStepsRead)
    }

    func testAStepsOnlySyncAfterMidnightAlsoReadsYesterdaysActivity() async throws {
        let h = try SyncHarness()
        let result = await h.run(SyncOptions.stepsOnly(yesterday: true))
        XCTAssertEqual(h.fake.commands, [.activity(daysAgo: 0), .activity(daysAgo: 1)])
        XCTAssertEqual(SyncPlan.historyCommands(scope: .steps(yesterday: true), today: today),
                       [.activity(daysAgo: 0), .activity(daysAgo: 1)])
        XCTAssertEqual(result.rows, ["steps": 6])
        XCTAssertTrue(result.todaysStepsRead)
        XCTAssertTrue(result.yesterdaysStepsRead)
        XCTAssertFalse(SyncScope.todayAndYesterday.isStepsOnly)
        XCTAssertFalse(SyncScope.full.isStepsOnly)
    }

    func testAStepsOnlySyncNeverCountsAsTheHistoryPullTheClockWaitsFor() async throws {
        // Even an owner build asked to set the clock: two activity replies are not the history pull, so
        // the guard refuses the clock and nothing is written.
        let h = try SyncHarness(build: .owner, marker: .owner)
        var options = SyncOptions.stepsOnly(yesterday: false)
        options.setClock = true
        let result = await h.run(options)
        XCTAssertFalse(h.fake.commands.contains(where: isSetTime))
        XCTAssertNil(h.fake.clockSetTo)
        XCTAssertEqual(result.refusals.first?.refusal.kind, .needsHistoryFirst)
    }

    func testAPartialSyncWhoseTodaysStepsTimedOutDidNotReadThem() async throws {
        // The steps request times out but the rest of the sync comes through: partial, and today's steps
        // are not counted as read, so the app keeps the earlier "as of" time.
        let h = try SyncHarness()
        h.fake.script(.activity(daysAgo: 0), [])
        let result = await h.run(SyncOptions(scope: .todayOnly))
        XCTAssertEqual(h.statuses(result, .activity(daysAgo: 0)), [.timedOut])
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertFalse(result.todaysStepsRead)
        XCTAssertEqual(result.rows["hr"], 22)
    }

    func testTheLiveOpenFlagSendsBothLiveStopsFirst() async throws {
        let h = try SyncHarness()
        let result = await h.run(SyncOptions(liveOpen: true))
        XCTAssertEqual(Array(h.fake.commands.prefix(3)), [.liveStop(.heartRate), .liveStop(.spo2), .battery])
        XCTAssertEqual(h.statuses(result, .liveStop(.heartRate)), [.noReplyNeeded])
        XCTAssertEqual(h.statuses(result, .liveStop(.spo2)), [.noReplyNeeded])
        XCTAssertEqual(result.outcome, .complete)
    }

    func testNoDataRepliesAreComplete() async throws {
        let h = try SyncHarness()
        h.fake.emptyActivityDays = [5, 6]
        h.fake.script(.hrLog(day: SyncFixture.day(6)), SyntheticRing.heartRateLogNoData().map { .uart($0) })
        h.fake.script(.v2(.spo2), SyntheticRing.chunks(SyntheticRing.emptyFrame(.spo2)).map { .bigData($0) })
        let result = await h.run()
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertEqual(result.rows["steps"], 15)
        XCTAssertEqual(result.rows["hr"], 132)
        XCTAssertEqual(result.rows["spo2"] ?? 0, 0)
    }

    // MARK: Settings

    func testReadOnlyModeOnlyReportsSettingsDrift() async throws {
        let h = try SyncHarness(build: .readOnly)
        let profile = try SettingsProfile([.heartRate(enabled: true, intervalMinutes: 5), .spo2(enabled: true)])
        let result = await h.run(SyncOptions(settingsProfile: profile))
        XCTAssertEqual(result.settingsDrift, [.heartRate(enabled: true, intervalMinutes: 5)])
        XCTAssertFalse(h.fake.commands.contains { if case .settingsWrite = $0 { return true }; return false })
        XCTAssertTrue(h.fake.settings.contains(.heartRate(enabled: true, intervalMinutes: 10)))
    }

    func testOwnerModeWritesDriftedSettingsAndReadsThemBack() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        let wanted = RingSetting.heartRate(enabled: true, intervalMinutes: 5)
        let profile = try SettingsProfile([wanted, .spo2(enabled: true)])
        let result = await h.run(SyncOptions(settingsProfile: profile))

        let commands = h.fake.commands
        let write = try XCTUnwrap(commands.firstIndex(of: .settingsWrite(wanted)))
        XCTAssertEqual(commands[write + 1], .settingsRead(.heartRate))
        XCTAssertLessThan(write, try XCTUnwrap(commands.firstIndex(where: isHistory)))
        XCTAssertEqual(commands.filter { if case .settingsWrite = $0 { return true }; return false }.count, 1)
        XCTAssertEqual(result.settingsDrift, [])
        XCTAssertTrue(result.settings.contains(wanted))
        XCTAssertTrue(h.fake.settings.contains(wanted))
        XCTAssertEqual(result.outcome, .complete)
    }

    /// The first sync with a ring that records already, set differently: each differing setting is changed, as
    /// the text before the tap says, and read back.
    func testARingThatRecordsAlreadyGetsTheAppsSettings() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        h.fake.settings = [.heartRate(enabled: true, intervalMinutes: 5), .spo2(enabled: true), .stress(enabled: false),
                           .hrv(enabled: true), .temperature(enabled: true)]
        let profile = try SettingsProfile([.heartRate(enabled: true, intervalMinutes: 30), .spo2(enabled: true),
                                           .stress(enabled: true), .hrv(enabled: true), .temperature(enabled: true)])
        let result = await h.run(SyncOptions(settingsProfile: profile, setClock: true))
        let writes = h.fake.commands.compactMap { command -> RingSetting? in
            if case .settingsWrite(let setting) = command { return setting }
            return nil
        }
        XCTAssertEqual(writes, [.heartRate(enabled: true, intervalMinutes: 30), .stress(enabled: true)])
        XCTAssertEqual(profile.unconfirmed(by: result.settings), [])
        // The time goes out last, after the history; this ring gives no answer to it.
        let commands = h.fake.commands
        let time = try XCTUnwrap(commands.firstIndex { if case .setTime = $0 { return true }; return false })
        XCTAssertGreaterThan(time, try XCTUnwrap(commands.lastIndex(where: isHistory)))
        XCTAssertNotNil(result.clockSetTo)
    }

    /// The ring reads back another setting than the one it was sent: no sync error, and not confirmed.
    func testAMismatchedReadBackIsNotASyncError() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        let wanted = RingSetting.heartRate(enabled: true, intervalMinutes: 5)
        h.fake.script(.settingsWrite(wanted), [])
        let profile = try SettingsProfile([wanted])
        let result = await h.run(SyncOptions(settingsProfile: profile))
        XCTAssertNil(result.failure)
        XCTAssertEqual(profile.unconfirmed(by: result.settings), [wanted])
    }

    /// The ring takes "every 10 min" and then the read-back is lost or the connection drops, before or after the
    /// write's own answer: the old interval, read before the write, is never given as what the ring does.
    func testASettingSentButNotReadBackIsNotConfirmed() async throws {
        let ten = RingSetting.heartRate(enabled: true, intervalMinutes: 10)
        let spo2 = RingSetting.spo2(enabled: true)
        for step in ["read-back lost", "dropped at the read-back", "dropped at the write", "dropped at the second read-back"] {
            let h = try SyncHarness(build: .owner, marker: .owner)
            h.fake.settings = [.heartRate(enabled: true, intervalMinutes: 30), .spo2(enabled: false), .stress(enabled: true),
                               .hrv(enabled: true), .temperature(enabled: false)]
            let profile = try SettingsProfile([ten, spo2, .stress(enabled: true)])
            // The first read of each kind, before any write, is answered from the ring's own settings.
            func after(_ kind: SettingKind, _ replies: [FakeRing.Reply]) {
                let before = h.fake.settings.first { $0.kind == kind }!
                h.fake.script(.settingsRead(kind), [.uart(SyntheticRing.settingsRead(before))])
                h.fake.script(.settingsRead(kind), replies)
            }
            switch step {
            case "read-back lost": after(.heartRate, [])
            case "dropped at the read-back": after(.heartRate, [.disconnect("gone")])
            case "dropped at the write": h.fake.script(.settingsWrite(ten), [.disconnect("gone")])
            default: after(.spo2, [.disconnect("gone")])
            }
            let result = await h.run(SyncOptions(settingsProfile: profile))
            XCTAssertNotNil(result.failure, step)
            XCTAssertTrue(h.fake.commands.contains(.settingsWrite(ten)), step)
            switch step {
            case "read-back lost":
                XCTAssertEqual(result.settingsUnconfirmed, [.heartRate], step)
                XCTAssertEqual(result.settingsDrift, [ten], step)
                XCTAssertEqual(result.settingsInWords,
                               "Heart rate not confirmed · SpO2 on · Stress on · HRV on · Temperature off", step)
            case "dropped at the read-back":
                XCTAssertEqual(result.settingsUnconfirmed, [.heartRate, .spo2], step)
                XCTAssertEqual(result.settingsDrift, [ten, spo2], step)
                XCTAssertEqual(result.settingsInWords,
                               "Heart rate not confirmed · SpO2 not confirmed · Stress on · HRV on · Temperature off", step)
            case "dropped at the write":
                // SpO2 was never sent: what was read of it still holds.
                XCTAssertEqual(result.settingsUnconfirmed, [.heartRate], step)
                XCTAssertEqual(result.settingsDrift, [ten, spo2], step)
                XCTAssertEqual(result.settingsInWords,
                               "Heart rate not confirmed · SpO2 off · Stress on · HRV on · Temperature off", step)
            default:
                XCTAssertEqual(result.settingsUnconfirmed, [.spo2], step)
                XCTAssertEqual(result.settingsDrift, [spo2], step)
                XCTAssertEqual(result.settingsInWords,
                               "Heart rate every 10 min · SpO2 not confirmed · Stress on · HRV on · Temperature off", step)
            }
            var known = SettingsKnown(confirmed: true)
            known.take(result.settings, for: profile)
            XCTAssertEqual(known.confirmed, false, step)
            XCTAssertEqual(known.toPass(profile), profile, "the next whole sync puts it right: \(step)")
            let next = await h.run(SyncOptions(settingsProfile: profile))
            XCTAssertEqual(next.settingsUnconfirmed, [], step)
            XCTAssertEqual(next.settingsInWords, "Heart rate every 10 min · SpO2 on · Stress on · HRV on · Temperature off", step)
        }
    }

    func testTheTimeIsNotSentWhenAPartOfTheHistoryIsMissing() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        h.fake.script(.hrLog(day: SyncFixture.day(3)), [])
        let result = await h.run(SyncOptions(setClock: true))
        XCTAssertNil(result.clockSetTo)
        XCTAssertNil(h.fake.clockSetTo)
    }

    /// The phone's setup: owner mode with settings writes off. The clock is set after the history, and
    /// no settings write is sent even when a profile is passed.
    func testOwnerModeWithSettingsWritesOffSetsOnlyTheClock() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner, settingsWrites: false)
        let profile = try SettingsProfile([.heartRate(enabled: true, intervalMinutes: 5), .spo2(enabled: true)])
        let result = await h.run(SyncOptions(settingsProfile: profile, setClock: true))

        XCTAssertFalse(h.fake.commands.contains { if case .settingsWrite = $0 { return true }; return false })
        XCTAssertEqual(result.settingsDrift, [.heartRate(enabled: true, intervalMinutes: 5)])
        XCTAssertTrue(h.fake.settings.contains(.heartRate(enabled: true, intervalMinutes: 10)))
        XCTAssertNotNil(result.clockSetTo)
        XCTAssertNotNil(h.fake.clockSetTo)
        XCTAssertEqual(result.outcome, .complete)
    }

    // MARK: When things go wrong

    func testATimeoutKeepsGoingAndTheSyncIsPartial() async throws {
        let h = try SyncHarness()
        h.fake.script(.activity(daysAgo: 2), [])
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .activity(daysAgo: 2)), [.timedOut])
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertEqual(result.failure, .incomplete(failedRequests: 1))
        // A partial sync: today's steps still came in whole.
        XCTAssertTrue(result.todaysStepsRead)
        var rows = SyncFixture.fullRows
        rows["steps"] = 18
        XCTAssertEqual(result.rows, rows)
        // Every later request still went out, and the run is logged as failed with the reason.
        XCTAssertEqual(h.fake.commands.last, .battery)
        XCTAssertEqual(try h.runs().map(\.status), ["failed"])
        XCTAssertTrue(try h.runs()[0].notes.contains("incomplete"))
        // The wait was the first-reply limit, then the settle time.
        XCTAssertGreaterThanOrEqual(result.duration, SyncFixture.timeouts.firstReply + SyncFixture.timeouts.settle)
    }

    func testAStalledReplyKeepsWhatArrived() async throws {
        let h = try SyncHarness()
        let day = SyncFixture.day(1)
        let reply = SyntheticRing.heartRateLog(day: day)
        h.fake.script(.hrLog(day: day), [.uart(reply[0]), .uart(reply[1])])
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .hrLog(day: day)), [.stalled])
        XCTAssertEqual(result.steps.first { $0.command == .hrLog(day: day) }?.packets, 2)
        XCTAssertEqual(result.steps.first { $0.command == .hrLog(day: day) }?.rows, ["hr": 9])
        XCTAssertEqual(result.rows["hr"], 154 - 22 + 9)
        XCTAssertEqual(try h.rawCount(label: "hr:\(day.iso)"), 2)
        XCTAssertEqual(result.outcome, .partial)
    }

    func testStressAndHRVEndOnceTheWholeDayIsInEvenWithoutTheEndMarker() async throws {
        let h = try SyncHarness()
        h.fake.script(.stress, SyntheticRing.halfHourSeries(RingCommandID.stress, base: 20, endMarker: false)
            .map { .uart($0) })
        let result = await h.run()
        XCTAssertEqual(h.statuses(result, .stress), [.complete])
        XCTAssertEqual(result.rows["stress"], 48)
        XCTAssertEqual(result.outcome, .complete)
    }

    func testTheRingStoppingAnsweringEndsTheSync() async throws {
        let h = try SyncHarness()
        h.fake.script(.activity(daysAgo: 0), [])
        h.fake.script(.hrLog(day: today), [])
        let result = await h.run()

        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(result.failure, .ringStoppedAnswering)
        XCTAssertEqual(h.fake.commands.last, .hrLog(day: today))
        XCTAssertFalse(result.todaysStepsRead)
        XCTAssertEqual(h.fake.disconnectCount, 1)
        XCTAssertEqual(try h.runs().map(\.status), ["failed"])
        // What came before is kept.
        XCTAssertEqual(result.battery?.percent, 76)
        XCTAssertEqual(try h.history.batteryReadings().count, 1)
    }

    func testAnErrorReplyIsReportedAndTheSyncGoesOn() async throws {
        let h = try SyncHarness()
        h.fake.script(.hrv(daysAgo: 1), [.uart(SyntheticRing.errorReply(RingCommandID.hrv))])
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .hrv(daysAgo: 1)), [.errorReply(RingCommandID.hrv | 0x80)])
        XCTAssertEqual(result.rows["hrv"], 336 - 48)
        // The error reply itself is stored raw, under the request's label, and decodes to nothing.
        XCTAssertEqual(result.steps.first { $0.command == .hrv(daysAgo: 1) }?.packets, 1)
        XCTAssertEqual(try h.rawCount(label: "hrv:\(SyncFixture.day(1).iso)"), 1)
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertEqual(h.fake.commands.last, .battery)
    }

    func testADisconnectMidSyncKeepsThePartialReply() async throws {
        let h = try SyncHarness()
        let day = SyncFixture.day(3)
        let reply = SyntheticRing.heartRateLog(day: day)
        h.fake.script(.hrLog(day: day), [.uart(reply[0]), .uart(reply[1]), .disconnect("link lost")])
        let result = await h.run()

        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(result.failure, .disconnected("link lost"))
        XCTAssertEqual(h.statuses(result, .hrLog(day: day)), [.interrupted])
        // Days 0-2 complete, day 3's activity, and the first heart-rate packet of day 3.
        XCTAssertEqual(result.rows["steps"], 12)
        XCTAssertEqual(result.rows["hr"], 3 * 22 + 9)
        XCTAssertEqual(result.rows["hrv"], 3 * 48)
        XCTAssertEqual(try h.rawCount(label: "hr:\(day.iso)"), 2)
        XCTAssertEqual(h.fake.commands.last, .hrLog(day: day))
        XCTAssertEqual(h.fake.disconnectCount, 1)
        let runs = try h.runs()
        XCTAssertEqual(runs.map(\.status), ["failed"])
        XCTAssertTrue(runs[0].notes.contains("link lost"))
    }

    func testACorruptV2FrameIsStoredRawAndAskedForAgain() async throws {
        let h = try SyncHarness()
        let corrupt = SyntheticRing.corrupted(SyntheticRing.sleepFrame())
        h.fake.script(.v2(.sleep), SyntheticRing.chunks(corrupt).map { .bigData($0) })
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .v2(.sleep)), [.corruptFrameRetried, .complete])
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertEqual(result.rows["sleep_sessions"], 1)
        XCTAssertEqual(result.rows["skipped_frames"], 1)
        XCTAssertEqual(try h.rawCount(label: "big:sleep"), 4)
    }

    func testAFrameCorruptTwiceIsKeptRawButNeverDecoded() async throws {
        let h = try SyncHarness()
        let corrupt = SyntheticRing.corrupted(SyntheticRing.sleepFrame())
        h.fake.script(.v2(.sleep), SyntheticRing.chunks(corrupt).map { .bigData($0) })
        h.fake.script(.v2(.sleep), SyntheticRing.chunks(corrupt).map { .bigData($0) })
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .v2(.sleep)), [.corruptFrameRetried, .corruptFrame])
        XCTAssertNil(result.rows["sleep_sessions"])
        XCTAssertEqual(result.rows["skipped_frames"], 2)
        XCTAssertNil(try h.history.sleepRecord(for: today))
        XCTAssertEqual(result.outcome, .partial)
    }

    func testCancelStopsTheSyncAndKeepsWhatItGot() async throws {
        let h = try SyncHarness()
        let engine = h.engine
        h.fake.onWrite = { command in
            if command == .hrv(daysAgo: 2) { engine.cancel() }
        }
        let result = await h.run()

        XCTAssertEqual(result.outcome, .cancelled)
        XCTAssertEqual(result.failure, .cancelled)
        XCTAssertEqual(h.fake.commands.last, .hrv(daysAgo: 2))
        XCTAssertEqual(h.statuses(result, .hrv(daysAgo: 2)), [.interrupted])
        XCTAssertEqual(result.rows["steps"], 9)
        XCTAssertEqual(result.rows["hrv"], 2 * 48)
        XCTAssertEqual(h.fake.disconnectCount, 1)
        XCTAssertEqual(h.fake.holdCheckCount, 0)
        XCTAssertEqual(try h.runs().map(\.status), ["failed"])
        XCTAssertTrue(try h.runs()[0].notes.contains("cancelled"))

        // The cancel applies to that run only: without the hook, the next one runs in full.
        h.fake.onWrite = nil
        let again = await h.engine.run()
        XCTAssertEqual(again.outcome, .complete)
    }

    func testCancellingTheTaskThatRunsTheSyncLetsTheRingGoAndReportsNoHold() async throws {
        // The background time runs out: the app cancels the task that awaits `run`. The engine stops,
        // keeps what it stored, still asks the link to let the ring go (from the cancelled task), and does
        // not run the system-hold check, which could otherwise see this app's own connection.
        let h = try SyncHarness()
        h.fake.systemHold = true
        h.fake.onWrite = { command in
            if command == .hrv(daysAgo: 2) { withUnsafeCurrentTask { task in if let task { task.cancel() } } }
        }
        let engine = h.engine
        let task = Task { await engine.run() }
        let result = await task.value

        XCTAssertEqual(result.outcome, .cancelled)
        XCTAssertEqual(result.failure, .cancelled)
        XCTAssertEqual(h.fake.commands.last, .hrv(daysAgo: 2))
        XCTAssertEqual(result.rows["hrv"], 2 * 48)
        XCTAssertEqual(h.fake.disconnectCount, 1)
        XCTAssertEqual(h.fake.disconnectsWhileCancelled, 1)
        XCTAssertEqual(h.fake.holdCheckCount, 0)
        XCTAssertFalse(result.systemHold)
        XCTAssertEqual(try h.runs().map(\.status), ["failed"])
    }

    func testLatePacketsOfATimedOutRequestAreStoredWithItAndNotTakenByTheNext() async throws {
        // Day 1's heart-rate log answers only after the first-reply limit, inside the settle time.
        let h = try SyncHarness()
        let day = SyncFixture.day(1)
        let late: [FakeRing.Reply] = [.pause(SyncFixture.timeouts.firstReply + .milliseconds(500))]
            + SyntheticRing.heartRateLog(day: day).map { .uart($0) }
        h.fake.script(.hrLog(day: day), late)
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .hrLog(day: day)), [.timedOut])
        XCTAssertEqual(result.steps.first { $0.command == .hrLog(day: day) }?.packets, 3)
        XCTAssertEqual(try h.rawCount(label: "hr:\(day.iso)"), 3)
        XCTAssertEqual(result.rows["hr"], 154)
        // The next request got its own reply, complete, and nothing extra.
        XCTAssertEqual(h.statuses(result, .hrv(daysAgo: 1)), [.complete])
        XCTAssertEqual(result.steps.first { $0.command == .hrv(daysAgo: 1) }?.packets, 6)
        XCTAssertEqual(result.rows["hrv"], 336)
        XCTAssertEqual(result.unsolicitedPackets, 1)
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertEqual(result.failure, .incomplete(failedRequests: 1))
    }

    func testALateHRVReplyWithItsEndMarkerStaysWithItsOwnDay() async throws {
        let h = try SyncHarness()
        let late: [FakeRing.Reply] = [.pause(SyncFixture.timeouts.firstReply + .milliseconds(200))]
            + SyntheticRing.halfHourSeries(RingCommandID.hrv, base: 30).map { .uart($0) }
        h.fake.script(.hrv(daysAgo: 1), late)
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .hrv(daysAgo: 1)), [.timedOut])
        XCTAssertEqual(try h.rawCount(label: "hrv:\(SyncFixture.day(1).iso)"), 6)
        XCTAssertEqual(result.rows["hrv"], 336)
        XCTAssertEqual(h.statuses(result, .activity(daysAgo: 2)), [.complete])
        XCTAssertEqual(try h.rawCount(label: "steps:2"), 4)
    }

    func testAV2FrameOfAnotherTypeIsRoutedByItsTypeByte() async throws {
        // The sleep frame comes so late that the sleep request has given up and settled; it arrives while
        // the SpO2 request waits. It is stored in the SpO2 reply's batch and decoded as sleep (by byte 1),
        // and it does not end the SpO2 wait: the SpO2 frame does.
        let h = try SyncHarness()
        let pause = SyncFixture.timeouts.firstReply + SyncFixture.timeouts.settle + .milliseconds(500)
        let sleepChunks = SyntheticRing.chunks(SyntheticRing.sleepFrame())
        let spo2Chunks = SyntheticRing.chunks(SyntheticRing.spo2Frame())
        h.fake.script(.v2(.sleep), [.pause(pause)] + sleepChunks.map { .bigData($0) })
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .v2(.sleep)), [.timedOut])
        XCTAssertEqual(h.statuses(result, .v2(.spo2)), [.complete])
        XCTAssertEqual(try h.rawCount(label: "big:sleep"), 0)
        XCTAssertEqual(try h.rawCount(label: "big:spo2"), sleepChunks.count + spo2Chunks.count)
        XCTAssertEqual(result.rows["sleep_sessions"], 1)
        XCTAssertEqual(result.rows["spo2"], 48)
        XCTAssertNotNil(try h.history.sleepRecord(for: today))
        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.complete])
        XCTAssertEqual(result.outcome, .partial)
    }

    // MARK: Temperature: one V2 frame per day

    func testAllThreeTemperatureFramesAreStoredAndDecoded() async throws {
        let h = try SyncHarness()
        let result = await h.run()

        XCTAssertEqual(result.outcome, .complete)
        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.complete])
        let step = result.steps.first { $0.command == .v2(.temperature) }
        XCTAssertEqual(step?.packets, 3)
        XCTAssertEqual(step?.rows, ["temp": 144])
        for daysAgo in 0...2 {
            XCTAssertEqual(try h.temps(daysAgo: daysAgo).count, 48, "days_ago \(daysAgo)")
        }
        XCTAssertEqual(try h.temps(daysAgo: 3).count, 0)
        // One raw row per frame, in arrival order (days_ago 02, 01, 00), in one batch labelled big:temp.
        let rows = try h.history.database.rawPackets().filter { $0.label == "big:temp" }
        XCTAssertEqual(rows.map { PacketHex.decode($0.hex) ?? [] }, SyntheticRing.temperatureFrames())
        XCTAssertEqual(Set(rows.map(\.batch)).count, 1)
        // The request itself is unchanged: one write, the same bytes (docs/PROTOCOL.md §7).
        let writes = h.fake.writes.filter { $0.command == .v2(.temperature) }
        XCTAssertEqual(writes.map { RingHex.string($0.bytes) }, ["BC 25 01 00 3E 81 02"])
    }

    func testAMissingTodayFrameKeepsTheEarlierFramesAndDoesNotFailTheSync() async throws {
        let h = try SyncHarness()
        let frames = SyntheticRing.temperatureFrames()
        h.fake.script(.v2(.temperature), [.bigData(frames[0]), .bigData(frames[1])])
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.complete])
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertNil(result.failure)
        XCTAssertEqual(result.rows["temp"], 96)
        XCTAssertEqual(try h.rawCount(label: "big:temp"), 2)
        XCTAssertEqual(try h.temps(daysAgo: 2).count, 48)
        XCTAssertEqual(try h.temps(daysAgo: 1).count, 48)
        XCTAssertEqual(try h.temps(daysAgo: 0).count, 0)
        XCTAssertEqual(try h.runs().map(\.status), ["ok"])
        // The sync went on to its last request after the short frame gap.
        XCTAssertEqual(h.fake.commands.last, .battery)
        XCTAssertNotNil(result.battery)
    }

    func testATemperatureFrameCutOffMidwayKeepsTheWholeFrames() async throws {
        // Frame 02 whole, then only the first part of frame 01, then nothing: frame 02 is decoded, the
        // part is kept raw, and the step is complete.
        let h = try SyncHarness()
        let frames = SyntheticRing.temperatureFrames()
        let part = SyntheticRing.chunks(frames[1], size: 20)[0]
        h.fake.script(.v2(.temperature), [.bigData(frames[0]), .bigData(part)])
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.complete])
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertEqual(result.rows["temp"], 48)
        XCTAssertEqual(try h.rawCount(label: "big:temp"), 2)
        XCTAssertEqual(try h.temps(daysAgo: 2).count, 48)
    }

    func testATemperatureReplyInOneFrameStillWorks() async throws {
        // Every day in one frame, oldest first: it ends the reply at once, as before.
        let h = try SyncHarness()
        let payload = SyntheticRing.temperatureFrames().flatMap { Array($0.dropFirst(BigDataFrame.headerLength)) }
        let one = SyntheticRing.frame(type: BigDataType.temperature.rawValue, payload: payload)
        h.fake.script(.v2(.temperature), SyntheticRing.chunks(one).map { .bigData($0) })
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.complete])
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertEqual(result.rows, SyncFixture.fullRows)
        for daysAgo in 0...2 {
            XCTAssertEqual(try h.temps(daysAgo: daysAgo).count, 48, "days_ago \(daysAgo)")
        }

        // Today's frame alone ends the reply at once too.
        let single = try SyncHarness()
        single.fake.script(.v2(.temperature), [.bigData(SyntheticRing.temperatureFrame())])
        let alone = await single.run()
        XCTAssertEqual(single.statuses(alone, .v2(.temperature)), [.complete])
        XCTAssertEqual(alone.outcome, .complete)
        XCTAssertEqual(alone.rows["temp"], 48)
        XCTAssertEqual(try single.temps(daysAgo: 0).count, 48)
        XCTAssertEqual(try single.rawCount(label: "big:temp"), 1)
    }

    func testAReparseGivesTheSameTemperatures() async throws {
        let h = try SyncHarness()
        let result = await h.run()
        XCTAssertEqual(result.outcome, .complete)
        let before = try (0...2).map { try h.temps(daysAgo: $0) }
        XCTAssertEqual(before.map(\.count), [48, 48, 48])

        let reparse = try h.history.reparse()
        XCTAssertEqual(reparse.errors, [])
        XCTAssertEqual(reparse.totals["temp"], 144)
        let after = try (0...2).map { try h.temps(daysAgo: $0) }
        XCTAssertEqual(after, before)
    }

    func testACorruptTemperatureFrameIsAskedForAgainOnlyOnceTheRingHasFinished() async throws {
        // Frame 01 fails its CRC while the ring still has frame 00 to send. The reply waits for frame
        // 00, then the request is sent again: frame 00 of the first answer stays with the first answer
        // and cannot end the retry, and all three frames of the retry are kept.
        let h = try SyncHarness()
        let frames = SyntheticRing.temperatureFrames()
        let corrupt = SyntheticRing.corrupted(frames[1])
        h.fake.script(.v2(.temperature), [.bigData(frames[0]), .bigData(corrupt), .bigData(frames[2])])
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.corruptFrameRetried, .complete])
        XCTAssertEqual(result.steps.filter { $0.command == .v2(.temperature) }.map(\.packets), [3, 3])
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertEqual(result.rows["skipped_frames"], 1)
        XCTAssertEqual(try h.rawBatches(label: "big:temp"), [[frames[0], corrupt, frames[2]], frames])
        for daysAgo in 0...2 {
            XCTAssertEqual(try h.temps(daysAgo: daysAgo).count, 48, "days_ago \(daysAgo)")
        }
        // The same request bytes, twice; then the sync went on to its last request.
        let writes = h.fake.writes.filter { $0.command == .v2(.temperature) }
        XCTAssertEqual(writes.map { RingHex.string($0.bytes) }, ["BC 25 01 00 3E 81 02", "BC 25 01 00 3E 81 02"])
        XCTAssertEqual(h.fake.commands.last, .battery)
        XCTAssertNotNil(result.battery)
    }

    func testACorruptTodayTemperatureFrameIsAskedForAgainAfterTheQuietGap() async throws {
        // The last frame fails its CRC, so its days_ago cannot end the reply: the quiet gap does, and
        // the request is sent again.
        let h = try SyncHarness()
        let frames = SyntheticRing.temperatureFrames()
        let corrupt = SyntheticRing.corrupted(frames[2])
        h.fake.script(.v2(.temperature), [.bigData(frames[0]), .bigData(frames[1]), .bigData(corrupt)])
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.corruptFrameRetried, .complete])
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertEqual(result.rows["skipped_frames"], 1)
        XCTAssertEqual(try h.rawBatches(label: "big:temp"), [[frames[0], frames[1], corrupt], frames])
        for daysAgo in 0...2 {
            XCTAssertEqual(try h.temps(daysAgo: daysAgo).count, 48, "days_ago \(daysAgo)")
        }
    }

    func testATemperatureFrameCorruptTwiceKeepsTheGoodFrames() async throws {
        let h = try SyncHarness()
        let frames = SyntheticRing.temperatureFrames()
        let corrupt = SyntheticRing.corrupted(frames[1])
        h.fake.script(.v2(.temperature), [.bigData(frames[0]), .bigData(corrupt), .bigData(frames[2])])
        h.fake.script(.v2(.temperature), [.bigData(frames[0]), .bigData(corrupt), .bigData(frames[2])])
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.corruptFrameRetried, .corruptFrame])
        XCTAssertEqual(result.rows["skipped_frames"], 2)
        XCTAssertEqual(try h.rawCount(label: "big:temp"), 6)
        XCTAssertEqual(try h.temps(daysAgo: 2).count, 48)
        XCTAssertEqual(try h.temps(daysAgo: 1).count, 0)
        XCTAssertEqual(try h.temps(daysAgo: 0).count, 48)
        XCTAssertEqual(h.fake.commands.filter { $0 == .v2(.temperature) }.count, 2)
    }

    func testATodayTemperatureFrameLaterThanTheGapIsStoredWithItsReply() async throws {
        // Frame 00 comes after the quiet gap has ended the wait: the drain that follows keeps it in the
        // temperature batch, so it is not lost to the next request. The step stays complete.
        let h = try SyncHarness()
        let frames = SyntheticRing.temperatureFrames()
        let late = SyncFixture.timeouts.bigDataFrameGap + .milliseconds(300)
        XCTAssertLessThan(late, SyncFixture.timeouts.bigDataFrameGap + SyncFixture.timeouts.settle)
        h.fake.script(.v2(.temperature), [.bigData(frames[0]), .bigData(frames[1]), .pause(late),
                                          .bigData(frames[2])])
        let result = await h.run()

        XCTAssertEqual(h.statuses(result, .v2(.temperature)), [.complete])
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertEqual(result.rows["temp"], 144)
        XCTAssertEqual(try h.rawBatches(label: "big:temp"), [frames])
        for daysAgo in 0...2 {
            XCTAssertEqual(try h.temps(daysAgo: daysAgo).count, 48, "days_ago \(daysAgo)")
        }
        XCTAssertEqual(h.fake.commands.last, .battery)
        XCTAssertNotNil(result.battery)
    }

    func testAFailedConnectWritesNothingAndIsLogged() async throws {
        let h = try SyncHarness()
        h.fake.connectError = .ringNotFound
        let result = await h.run()

        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(result.failure, .connect(.ringNotFound))
        XCTAssertTrue(h.fake.writes.isEmpty)
        XCTAssertTrue(result.steps.isEmpty)
        XCTAssertEqual(h.fake.disconnectCount, 1)
        XCTAssertEqual(try h.runs().map(\.status), ["failed"])
    }

    func testADiscoveryFailureWritesNothing() async throws {
        let h = try SyncHarness()
        h.fake.discoverError = .missingCharacteristic("uartWrite")
        let result = await h.run()
        XCTAssertEqual(result.failure, .discovery(.missingCharacteristic("uartWrite")))
        XCTAssertTrue(h.fake.writes.isEmpty)
        XCTAssertEqual(h.fake.disconnectCount, 1)
    }

    func testTheSystemHoldIsReported() async throws {
        let h = try SyncHarness()
        h.fake.systemHold = true
        let result = await h.run()
        XCTAssertTrue(result.systemHold)
        XCTAssertEqual(h.fake.holdCheckCount, 1)

        let held = try SyncHarness()
        held.fake.connectError = .heldBySystem
        let failed = await held.run()
        XCTAssertTrue(failed.systemHold)
        XCTAssertEqual(failed.failure, .connect(.heldBySystem))
    }

    func testThePinnedRingPairedToThisPhoneSyncsThroughTheSystemsLinkAndIsNoHold() async throws {
        // The ring asked iOS to pair and iOS keeps it connected. That is normal: the sync goes through
        // the system's link, reads everything, and no hold is reported afterwards, although iOS still
        // holds the ring when the sync has let go.
        let h = try SyncHarness()
        h.fake.systemLink = .pinnedRing
        let result = await h.run()

        XCTAssertEqual(result.outcome, .complete)
        XCTAssertNil(result.failure)
        XCTAssertEqual(result.rows, SyncFixture.fullRows)
        XCTAssertEqual(h.fake.connectsThroughSystemLink, 1)
        XCTAssertFalse(result.systemHold)
        XCTAssertEqual(h.fake.holdCheckCount, 1)
        XCTAssertEqual(h.fake.disconnectCount, 1)
        XCTAssertEqual(h.fake.systemLink, .pinnedRing)
        XCTAssertEqual(try h.runs().map(\.status), ["ok"])
        // Still read-only through that link: no clock set and no settings written.
        XCTAssertNil(h.fake.clockSetTo)
        XCTAssertFalse(h.fake.commands.contains { if case .settingsWrite = $0 { return true } else { return false } })

        // The next sync uses the same link again.
        let again = await h.engine.run()
        XCTAssertEqual(again.outcome, .complete)
        XCTAssertFalse(again.systemHold)
        XCTAssertEqual(h.fake.connectsThroughSystemLink, 2)
    }

    func testAnotherRingPairedToThisPhoneIsRefusedAndReported() async throws {
        // Another ring is paired to this phone, and the pinned ring is not advertising: the connect waits
        // its whole timeout, then ends with heldBySystem, and the hold is reported.
        let h = try SyncHarness()
        h.fake.systemLink = .otherRing
        h.fake.ringAdvertising = false
        let result = await h.run()

        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(result.failure, .connect(.heldBySystem))
        XCTAssertTrue(result.systemHold)
        XCTAssertTrue(h.fake.writes.isEmpty)
        XCTAssertEqual(h.fake.connectsThroughSystemLink, 0)
        XCTAssertEqual(h.fake.connectsByScan, 0)
        XCTAssertGreaterThanOrEqual(h.fake.clock.elapsed, SyncFixture.timeouts.connect)
        XCTAssertEqual(h.fake.disconnectCount, 1)
        XCTAssertEqual(try h.runs().map(\.status), ["failed"])
    }

    func testAnotherRingPairedToThisPhoneDoesNotStopTheChosenRingThatAdvertises() async throws {
        // As on the phone: the scan still runs while another ring is held, and reaching the chosen ring
        // by its advertisement is a normal sync with no hold reported.
        let h = try SyncHarness()
        h.fake.systemLink = .otherRing
        let result = await h.run()

        XCTAssertEqual(result.outcome, .complete)
        XCTAssertNil(result.failure)
        XCTAssertFalse(result.systemHold)
        XCTAssertEqual(h.fake.connectsByScan, 1)
        XCTAssertEqual(h.fake.connectsThroughSystemLink, 0)
    }

    func testTheChosenRingAndAnotherRingBothPairedSyncsTheChosenOne() async throws {
        // The "two rings paired to this phone" case: the pinned ring's own link is used, by its
        // identifier, and the other ring held at the same time is no hold.
        let h = try SyncHarness()
        h.fake.systemLink = .pinnedAndOtherRing
        h.fake.ringAdvertising = false
        let result = await h.run()

        XCTAssertEqual(result.outcome, .complete)
        XCTAssertFalse(result.systemHold)
        XCTAssertEqual(h.fake.connectsThroughSystemLink, 1)
        XCTAssertEqual(h.fake.connectsByScan, 0)
    }

    func testTheSystemsLinkComingBackDuringTheConnectIsUsed() async throws {
        // The paired ring was not connected when the sync started (it just came back into range, or
        // Bluetooth was just turned back on). iOS brings its own link back a moment later, and the ring
        // stops advertising: the connect by identifier that runs alongside the scan completes then,
        // instead of waiting out the timeout and ending with ringNotFound.
        let h = try SyncHarness()
        h.fake.ringAdvertising = false
        h.fake.systemLinkReturnsAfter = .seconds(2)
        let result = await h.run()

        XCTAssertEqual(result.outcome, .complete)
        XCTAssertNil(result.failure)
        XCTAssertFalse(result.systemHold)
        XCTAssertEqual(h.fake.connectsThroughSystemLink, 1)
        XCTAssertEqual(h.fake.systemLink, .pinnedRing)
        XCTAssertEqual(result.rows, SyncFixture.fullRows)

        // Also with another ring paired at the same time.
        let both = try SyncHarness()
        both.fake.systemLink = .otherRing
        both.fake.ringAdvertising = false
        both.fake.systemLinkReturnsAfter = .seconds(2)
        let second = await both.run()
        XCTAssertEqual(second.outcome, .complete)
        XCTAssertFalse(second.systemHold)
        XCTAssertEqual(both.fake.systemLink, .pinnedAndOtherRing)
    }

    func testARingThatNeverShowsUpIsNotFound() async throws {
        // Nothing held and no advertisement (the Mac holds the ring): not found after the timeout, no hold.
        let h = try SyncHarness()
        h.fake.ringAdvertising = false
        h.fake.systemLinkReturnsAfter = SyncFixture.timeouts.connect + .seconds(1)
        let result = await h.run()

        XCTAssertEqual(result.failure, .connect(.ringNotFound))
        XCTAssertFalse(result.systemHold)
        XCTAssertTrue(h.fake.writes.isEmpty)
    }

    func testAPinWithoutThisPhonesIdentifierCannotUseTheSystemsLink() async throws {
        // The pinned ring held by iOS cannot be recognised without the identifier, so it counts as
        // another ring: heldBySystem. An advertisement doesn't help: the address alone proves nothing (R3).
        let h = try SyncHarness()
        h.fake.systemLink = .pinnedRing
        h.fake.pinHasIdentifier = false
        h.fake.ringAdvertising = false
        h.fake.systemLinkReturnsAfter = .seconds(2)
        let refused = await h.run()
        XCTAssertEqual(refused.failure, .connect(.heldBySystem))
        XCTAssertTrue(refused.systemHold)
        XCTAssertEqual(h.fake.connectsThroughSystemLink, 0)

        h.fake.ringAdvertising = true
        let still = await h.engine.run()
        XCTAssertEqual(still.failure, .connect(.heldBySystem))
        XCTAssertEqual(h.fake.connectsByScan, 0)
        XCTAssertTrue(h.fake.writes.isEmpty)
    }

    func testUnsolicitedAndBrokenPacketsAreIgnored() async throws {
        let h = try SyncHarness()
        let event = SyntheticRing.packet(RingCommandID.deviceEvent, [0x0C, 50, 0])
        h.fake.script(.battery, [.uart(event), .uart([0x03, 0x01, 0x02]), .uart(SyntheticRing.battery(
            BatteryStatus(percent: 64, charging: true)))])
        let result = await h.run()
        XCTAssertEqual(h.statuses(result, .battery), [.complete, .complete])
        XCTAssertEqual(result.unsolicitedPackets, 2)
        XCTAssertEqual(result.badPackets, 1)
        XCTAssertEqual(result.outcome, .complete)
        // The closing read (the healthy answer) is the battery the result reports.
        XCTAssertEqual(result.battery?.percent, 76)
    }

    func testProgressEndsFinished() async throws {
        let h = try SyncHarness()
        _ = await h.run()
        let stages = h.progress.all
        XCTAssertEqual(stages.first?.stage, .connecting)
        XCTAssertEqual(stages.last?.stage, .finished(.complete))
        XCTAssertEqual(stages.last?.fractionComplete, 1)
        XCTAssertTrue(stages.contains { $0.stage == .request(.v2(.temperature)) })
        let fractions = stages.map(\.fractionComplete)
        XCTAssertEqual(fractions, fractions.sorted())
    }

    /// Leftover #13: disconnecting during settings read-back must still publish the read-backs
    /// that already arrived and report only the unverified writes in `settingsDrift`.
    func testDisconnectDuringSettingsReadBackKeepsConfirmedChangesAndMarksRemainingAsDrift() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        h.fake.settings = [
            .heartRate(enabled: true, intervalMinutes: 30),
            .spo2(enabled: true),
            .stress(enabled: true),
            .hrv(enabled: true),
            .temperature(enabled: true),
        ]
        let profile = try SettingsProfile([
            .heartRate(enabled: true, intervalMinutes: 5),
            .spo2(enabled: false),
            .stress(enabled: false),
            .hrv(enabled: true),
            .temperature(enabled: true),
        ])
        // First read of stress succeeds (initial read); second read of stress (verification read-back) drops link.
        h.fake.script(.settingsRead(.stress), [.uart(SyntheticRing.settingsRead(.stress(enabled: true)))])
        h.fake.script(.settingsRead(.stress), [.disconnect("dropped_mid_verify")])

        let result = await h.run(SyncOptions(settingsProfile: profile))
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertTrue(result.settings.contains(.heartRate(enabled: true, intervalMinutes: 5)),
                      "Confirmed HR read-back must be published even when a later read-back disconnects")
        XCTAssertTrue(result.settings.contains(.spo2(enabled: false)),
                      "Confirmed SpO2 read-back must be published even when a later read-back disconnects")
        XCTAssertEqual(result.settingsDrift, [.stress(enabled: false)],
                       "Only the unverified stress change should remain in settingsDrift")
    }

    /// Issue #269 point 1: when disconnectAndDrain times out (a late 0x81 could still be queued),
    /// the silent clock write must stay uncertain rather than being promoted to `.sent`.
    func testTimedOutDisconnectDrainKeepsSilentClockWriteUncertain() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        h.fake.disconnectDrainTimesOut = true
        let result = await h.run(SyncOptions(scope: .full, setClock: true))
        XCTAssertEqual(result.outcome, .complete)
        let write = try XCTUnwrap(result.clockWrite)
        XCTAssertEqual(write.outcome, .unconfirmed,
                       "A timed-out disconnect drain must never promote a silent clock write to .sent")
        XCTAssertFalse(write.kept.sure)
        XCTAssertFalse(write.kept.took)
    }
}
