// RingDiaryCore: App lock (Ring tab > Settings > Display) and the check that it is the phone's owner who shares a
// report or restores a backup. The rules only; the app asks iOS (`DeviceOwner`) and draws the cover (`AppLock`).
import Foundation

/// What iOS said when Raavu asked for Face ID, Touch ID or the passcode. Raavu never sees the face, the finger or
/// the code.
public enum OwnerAnswer: Sendable, Equatable {
    case confirmed
    /// Cancelled, failed, or stopped by iOS.
    case refused
    /// The iPhone has no passcode, so iOS has nothing to ask.
    case noPasscode

    /// Deleting, sharing and restoring each have a step of their own before this one, so a phone without a passcode
    /// may go on. The app lock may not: without a passcode it could never hold.
    public var allowsAction: Bool { self != .refused }
}

/// The answer to the question before one action (`AppLockFlow.confirm`).
public enum OwnerCheck: Sendable, Equatable {
    case goAhead, notConfirmed
    /// Raavu left the screen, or the page closed or shows other days, while iOS was asking: nothing happens.
    case outdated
}

/// The app lock. Off until the person turns it on. Once on, the app opens covered; one confirmation opens it until
/// Raavu leaves the screen. The ring's sync, the backups and the reminders never wait for it.
@MainActor
public final class AppLockFlow {
    public enum Cover: Sendable, Equatable {
        case none
        /// Raavu is open but not in front (the app switcher, Control Center, a question from iOS): covered, no button.
        case plain
        /// Locked, with the button to unlock and why the last try didn't.
        case locked(OwnerAnswer?)
    }

    public static let key = "display.app-lock"

    private let isOn: () -> Bool
    private let save: (Bool) -> Void
    private let ask: (String) async -> OwnerAnswer
    /// Called after each change of `cover`, `message` or the switch.
    public var changed: () -> Void = {}

    private var unlocked: Bool
    private var inFront = false
    /// iOS is asked by itself once for each time Raavu comes to the front from the background, so a cancelled
    /// question, which also makes the app active again, never starts the next one.
    private var askedThisVisit = false
    private var asking = false
    private var lastAnswer: OwnerAnswer?
    /// Goes up each time Raavu leaves for the background: an answer to an older question opens and allows nothing.
    private var visit = 0

    /// Why the switch didn't change, for the line under it.
    public private(set) var message: String?

    public init(isOn: @escaping () -> Bool, save: @escaping (Bool) -> Void,
                ask: @escaping (String) async -> OwnerAnswer) {
        self.isOn = isOn
        self.save = save
        self.ask = ask
        unlocked = !isOn()
    }

    public var cover: Cover {
        guard isOn() else { return .none }
        if !unlocked { return .locked(asking ? nil : lastAnswer) }
        return inFront ? .none : .plain
    }

    /// Raavu is in front and can be used. True when iOS should be asked now (`unlock`).
    public func came() -> Bool {
        inFront = true
        if !isOn() { unlocked = true }
        let ask = !unlocked && !asking && !askedThisVisit
        if ask { askedThisVisit = true }
        changed()
        return ask
    }

    /// Something stands in front of Raavu, or it is about to leave.
    public func stoodAside() {
        inFront = false
        changed()
    }

    /// Raavu is off the screen: locked again.
    public func left() {
        inFront = false
        askedThisVisit = false
        visit += 1
        lastAnswer = nil
        message = nil
        unlocked = !isOn()
        changed()
    }

    /// Asks iOS, also from the Unlock button. A second tap while iOS asks does nothing.
    public func unlock() async {
        guard isOn(), !unlocked, !asking else { return }
        let answer = await question(AppLockWording.unlockReason)
        if answer.now {
            if answer.said == .confirmed { unlocked = true } else { lastAnswer = answer.said }
        }
        changed()
    }

    /// The switch, both ways, only after iOS confirmed the owner.
    public func setOn(_ on: Bool) async {
        guard on != isOn(), !asking else { return }
        message = nil
        let answer = await question(on ? AppLockWording.turnOnReason : AppLockWording.turnOffReason)
        if answer.now {
            switch answer.said {
            case .confirmed:
                unlocked = true
                save(on)
            case .noPasscode: message = AppLockWording.noPasscode
            case .refused: message = on ? AppLockWording.staysOff : AppLockWording.staysOn
            }
        }
        changed()
    }

    /// Asks iOS before sharing or restoring, also with App lock off. `stillWanted` is asked before the question and again
    /// after the answer.
    public func confirm(_ reason: String, stillWanted: () -> Bool = { true }) async -> OwnerCheck {
        guard stillWanted() else { return .outdated }
        let asked = visit
        let answer = await ask(reason)
        guard asked == visit, stillWanted() else { return .outdated }
        return answer.allowsAction ? .goAhead : .notConfirmed
    }

    private func question(_ reason: String) async -> (said: OwnerAnswer, now: Bool) {
        asking = true
        changed()
        let asked = visit
        let said = await ask(reason)
        asking = false
        return (said, asked == visit)
    }
}

public enum AppLockWording {
    public static let switchTitle = "App lock"
    public static let switchNote = "Opens Raavu only after Face ID, Touch ID or your iPhone passcode, each time you come back to it. "
        + "The widget then shows no scores. Syncs and reminders go on as before."
    public static let title = "Raavu is locked"
    public static let button = "Unlock"
    public static let refused = "That didn't work. Try again."
    public static let noPasscodeLocked = "This iPhone has no passcode, so Raavu can't check that it's you. Set one in iPhone Settings, "
        + "then try again."
    /// Under the switch.
    public static let noPasscode = "App lock needs a passcode on this iPhone. Set one in iPhone Settings first."
    public static let staysOff = "Not confirmed, so App lock stays off."
    public static let staysOn = "Not confirmed, so App lock stays on."
    /// The lines in the question iOS asks.
    public static let unlockReason = "Unlock Raavu to see your readings."
    public static let turnOnReason = "Confirm that you want to turn on App lock."
    public static let turnOffReason = "Confirm that you want to turn off App lock."
    public static let shareReason = "Confirm that you want to share your readings."
    public static let sharePictureReason = "Confirm that you want to share your tree ring picture."
    public static let restoreReason = "Confirm that you want to add a backup's history to this iPhone."
    public static let notShared = "Not confirmed, so nothing was made or shared."
    public static let notRestored = "Not confirmed, so nothing was restored."
    public static let notImported = "Not confirmed, so nothing was imported."

    public static func line(_ answer: OwnerAnswer?) -> String? {
        switch answer {
        case nil, .confirmed: nil
        case .refused: refused
        case .noPasscode: noPasscodeLocked
        }
    }

    public static let all = [switchTitle, switchNote, title, button, refused, noPasscodeLocked, noPasscode, staysOff, staysOn,
                             unlockReason, turnOnReason, turnOffReason, shareReason, sharePictureReason, restoreReason, notShared, notRestored, notImported]
}

extension DisplayPreferences {
    /// Whether the widget shows no readings: in Privacy mode (promise P2), and with App lock, because the Home Screen
    /// can be seen without unlocking Raavu.
    public static func widgetHidesReadings(privacyMode: Bool, appLock: Bool) -> Bool { privacyMode || appLock }
}
