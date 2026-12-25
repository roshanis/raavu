import XCTest
@testable import RingDiaryCore

@MainActor
final class AppLockTests: XCTestCase {
    /// iOS as the tests want it: the switch, the answers it gives, and something that happens while it asks.
    @MainActor
    private final class Phone {
        var on: Bool
        var answers: [OwnerAnswer] = []
        var reasons: [String] = []
        var whileAsking: () async -> Void = {}
        lazy var lock = AppLockFlow(isOn: { [unowned self] in on }, save: { [unowned self] in on = $0 },
                                    ask: { [unowned self] in await answer($0) })

        init(on: Bool, _ answers: OwnerAnswer...) {
            self.on = on
            self.answers = answers
        }

        private func answer(_ reason: String) async -> OwnerAnswer {
            reasons.append(reason)
            await whileAsking()
            return answers.isEmpty ? .refused : answers.removeFirst()
        }

        /// Raavu comes to the front, as the app does it.
        func open() async { if lock.came() { await lock.unlock() } }
    }

    func testOffUntilTurnedOnAndThenNothingIsCovered() async {
        let phone = Phone(on: false)
        XCTAssertEqual(phone.lock.cover, .none)
        await phone.open()
        phone.lock.stoodAside()
        XCTAssertEqual(phone.lock.cover, .none)
        phone.lock.left()
        await phone.open()
        XCTAssertEqual(phone.lock.cover, .none)
        XCTAssertEqual(phone.reasons, [])
    }

    func testAColdStartIsCoveredBeforeAnythingIsAsked() async {
        let phone = Phone(on: true, .confirmed)
        XCTAssertEqual(phone.lock.cover, .locked(nil))
        var during: AppLockFlow.Cover?
        phone.whileAsking = { during = phone.lock.cover }
        await phone.open()
        XCTAssertEqual(during, .locked(nil))
        XCTAssertEqual(phone.lock.cover, .none)
        XCTAssertEqual(phone.reasons, [AppLockWording.unlockReason])
    }

    /// One confirmation lasts while Raavu stays on the screen; the app switcher or Control Center only covers.
    func testOneConfirmationUntilRaavuLeavesTheScreen() async {
        let phone = Phone(on: true, .confirmed, .confirmed)
        await phone.open()
        phone.lock.stoodAside()
        XCTAssertEqual(phone.lock.cover, .plain)
        await phone.open()
        XCTAssertEqual(phone.lock.cover, .none)
        XCTAssertEqual(phone.reasons.count, 1)

        phone.lock.stoodAside()
        phone.lock.left()
        XCTAssertEqual(phone.lock.cover, .locked(nil))
        await phone.open()
        XCTAssertEqual(phone.lock.cover, .none)
        XCTAssertEqual(phone.reasons.count, 2)
    }

    /// iOS's own question makes the app inactive and then active again: that never asks a second time.
    func testACancelledQuestionLeavesTheButtonAndDoesNotAskAgainByItself() async {
        let phone = Phone(on: true, .refused, .confirmed)
        phone.whileAsking = { phone.lock.stoodAside(); await phone.open() }
        await phone.open()
        XCTAssertEqual(phone.lock.cover, .locked(.refused))
        await phone.open()
        await phone.open()
        XCTAssertEqual(phone.reasons.count, 1)
        phone.whileAsking = {}
        await phone.lock.unlock()   // the Unlock button
        XCTAssertEqual(phone.lock.cover, .none)
    }

    func testTappingUnlockTwiceAsksOnce() async {
        let phone = Phone(on: true, .refused, .confirmed)
        await phone.open()
        phone.whileAsking = { await phone.lock.unlock(); await phone.lock.setOn(false) }
        await phone.lock.unlock()
        XCTAssertEqual(phone.reasons.count, 2)
        XCTAssertTrue(phone.on)
    }

    /// The answer to a question from before Raavu left opens and changes nothing.
    func testAnAnswerAfterRaavuLeftCountsForNothing() async {
        let phone = Phone(on: true, .confirmed)
        phone.whileAsking = { phone.lock.left() }
        await phone.open()
        XCTAssertEqual(phone.lock.cover, .locked(nil))

        let other = Phone(on: false, .confirmed)
        await other.open()
        other.whileAsking = { other.lock.left() }
        await other.lock.setOn(true)
        XCTAssertFalse(other.on)
    }

    func testTheSwitchMovesOnlyWhenTheOwnerConfirms() async {
        for on in [false, true] {
            let phone = Phone(on: on, .confirmed, .refused, .noPasscode, .confirmed)
            if on { await phone.open() } else { phone.answers.removeFirst(); await phone.open() }
            await phone.lock.setOn(!on)
            XCTAssertEqual(phone.on, on)
            XCTAssertEqual(phone.lock.message, on ? AppLockWording.staysOn : AppLockWording.staysOff)
            await phone.lock.setOn(!on)
            XCTAssertEqual(phone.on, on)
            XCTAssertEqual(phone.lock.message, AppLockWording.noPasscode)
            await phone.lock.setOn(!on)
            XCTAssertEqual(phone.on, !on)
            XCTAssertNil(phone.lock.message)
            XCTAssertEqual(phone.lock.cover, .none, "turning it on does not lock the person out at once")
        }
    }

    /// The passcode was taken off after App lock was turned on: it stays closed and says what to do.
    func testWithoutAPasscodeItStaysLocked() async {
        let phone = Phone(on: true, .noPasscode)
        await phone.open()
        XCTAssertEqual(phone.lock.cover, .locked(.noPasscode))
        XCTAssertEqual(AppLockWording.line(.noPasscode), AppLockWording.noPasscodeLocked)
    }

    /// Delete all my data takes the switch along with the other settings.
    func testAfterTheSettingsAreDeletedNothingIsLocked() async {
        let phone = Phone(on: true, .confirmed)
        await phone.open()
        phone.on = false
        phone.lock.left()
        await phone.open()
        XCTAssertEqual(phone.lock.cover, .none)
    }

    func testEachActionAsksAnewAndOnlyForWhatIsStillWanted() async {
        XCTAssertTrue(OwnerAnswer.confirmed.allowsAction)
        XCTAssertTrue(OwnerAnswer.noPasscode.allowsAction)
        XCTAssertFalse(OwnerAnswer.refused.allowsAction)
        let phone = Phone(on: false, .confirmed, .confirmed, .noPasscode, .refused)
        for result in [OwnerCheck.goAhead, .goAhead, .goAhead, .notConfirmed] {
            let got = await phone.lock.confirm(AppLockWording.shareReason)
            XCTAssertEqual(got, result)
        }
        XCTAssertEqual(phone.reasons.count, 4)
        // The page closed, or other days were picked, while iOS asked.
        phone.answers = [.confirmed]
        var wanted = true
        phone.whileAsking = { wanted = false }
        let changed = await phone.lock.confirm(AppLockWording.shareReason) { wanted }
        XCTAssertEqual(changed, .outdated)
        let late = await phone.lock.confirm(AppLockWording.shareReason) { wanted }
        XCTAssertEqual(late, .outdated)
        XCTAssertEqual(phone.reasons.count, 5, "a page that closed already asks nothing")
    }

    /// A yes that arrives after Raavu left the screen makes, shares and restores nothing, also when it is open again by then.
    func testAYesFromBeforeRaavuWasLeftCountsForNothing() async {
        for on in [false, true] {
            let phone = Phone(on: on, .confirmed, .confirmed, .confirmed)
            await phone.open()
            phone.whileAsking = {
                phone.whileAsking = {}
                phone.lock.left()
                await phone.open()
            }
            let old = await phone.lock.confirm(AppLockWording.restoreReason)
            XCTAssertEqual(old, .outdated)
            phone.answers = [.confirmed]
            // Control Center or the question itself in front of Raavu is not leaving it.
            phone.whileAsking = { phone.lock.stoodAside(); _ = phone.lock.came() }
            let new = await phone.lock.confirm(AppLockWording.restoreReason)
            XCTAssertEqual(new, .goAhead)
        }
    }

    func testTheWidgetHidesReadingsWithEitherSwitch() {
        XCTAssertFalse(DisplayPreferences.widgetHidesReadings(privacyMode: false, appLock: false))
        XCTAssertTrue(DisplayPreferences.widgetHidesReadings(privacyMode: true, appLock: false))
        XCTAssertTrue(DisplayPreferences.widgetHidesReadings(privacyMode: false, appLock: true))
    }

    func testTheLockedScreenHoldsNoNumber() {
        for line in AppLockWording.all {
            XCTAssertNil(line.rangeOfCharacter(from: .decimalDigits), line)
            XCTAssertFalse(line.contains("\u{2014}"), line)
        }
    }
}
