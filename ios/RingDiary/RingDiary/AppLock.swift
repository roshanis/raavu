import LocalAuthentication
import RingDiaryCore
import SwiftUI
import UIKit

/// Asks iOS for Face ID, Touch ID or the passcode. A new question each time: no earlier answer counts.
enum DeviceOwner {
    /// Before sharing or restoring (`AppLockFlow.confirm`).
    @MainActor
    static func confirm(_ reason: String, stillWanted: () -> Bool = { true }) async -> OwnerCheck {
        await AppLock.shared.confirm(reason, stillWanted: stillWanted)
    }

    static func ask(_ reason: String) async -> OwnerAnswer {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return error?.code == LAError.passcodeNotSet.rawValue ? .noPasscode : .refused
        }
        return await withCheckedContinuation { done in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
                done.resume(returning: ok ? .confirmed : .refused)
            }
        }
    }
}

/// App lock for the screens (the rules are `AppLockFlow`'s). The cover is drawn twice: in the app's own window, so it
/// is there in the first frame, and in a window above everything, so an open sheet, alert or share sheet is covered
/// too. iOS's notices tell of leaving before it takes the app switcher's picture.
@MainActor
final class AppLock: ObservableObject {
    static let shared = AppLock()

    @Published private(set) var cover: AppLockFlow.Cover = .none
    @Published private(set) var isOn = false
    @Published private(set) var message: String?
    private let flow: AppLockFlow
    private var window: UIWindow?

    private init() {
        let defaults = UserDefaults.standard
        flow = AppLockFlow(isOn: { defaults.bool(forKey: AppLockFlow.key) },
                           save: { defaults.set($0, forKey: AppLockFlow.key) },
                           ask: { await DeviceOwner.ask($0) })
        cover = flow.cover
        isOn = defaults.bool(forKey: AppLockFlow.key)
        flow.changed = { [weak self] in self?.show() }
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ act: @escaping @MainActor (AppLock, UIWindowScene?) -> Void) {
            // UIKit posts these on the main thread, and without a queue they arrive before it goes on.
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                let scene = note.object as? UIWindowScene
                MainActor.assumeIsolated { if let self { act(self, scene) } }
            }
        }
        on(UIScene.willDeactivateNotification) { lock, scene in
            lock.makeWindow(scene)
            lock.flow.stoodAside()
        }
        on(UIScene.didEnterBackgroundNotification) { lock, _ in lock.flow.left() }
        on(UIScene.didActivateNotification) { lock, scene in
            lock.makeWindow(scene)
            if lock.flow.came() { Task { await lock.flow.unlock() } }
        }
    }

    func unlock() { Task { await flow.unlock() } }
    func setOn(_ on: Bool) { Task { await flow.setOn(on) } }
    func confirm(_ reason: String, stillWanted: () -> Bool) async -> OwnerCheck {
        await flow.confirm(reason, stillWanted: stillWanted)
    }

    private func show() {
        if cover != flow.cover { cover = flow.cover }
        if message != flow.message { message = flow.message }
        let now = UserDefaults.standard.bool(forKey: AppLockFlow.key)
        if isOn != now {
            isOn = now
            RingSyncModel.shared.privacyModeChanged()   // the widget follows at once
        }
        guard let window else { return }
        window.isHidden = cover == .none
        if case .locked = cover {
            // The keyboard is in a window above this one: a text being typed goes with it.
            for other in window.windowScene?.windows ?? [] where other !== window { other.endEditing(true) }
        }
    }

    /// One for the scene on the screen. iOS can drop a scene in the background while syncs keep Raavu running, and make a
    /// new one when it is opened again: a window of the old one would cover nothing.
    private func makeWindow(_ scene: UIWindowScene?) {
        guard let scene, window?.windowScene !== scene else { return }
        window?.isHidden = true
        let made = UIWindow(windowScene: scene)
        made.windowLevel = .alert + 1
        let host = UIHostingController(rootView: AppLockCover(lock: self))
        host.view.accessibilityViewIsModal = true
        made.rootViewController = host
        window = made
    }
}

/// What stands in front of everything while Raavu is locked or not in front. No reading is in it.
struct AppLockCover: View {
    @ObservedObject var lock: AppLock

    var body: some View {
        ZStack {
            Surface.page.ignoresSafeArea()
            if case .locked(let answer) = lock.cover { AppLockPage(answer: answer) { lock.unlock() } }
        }
        .tint(Ink.accent)
    }
}

struct AppLockPage: View {
    let answer: OwnerAnswer?
    let unlock: () -> Void

    var body: some View {
        // Scrolls only when the largest text sizes need it.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Surface.page)
    }

    private var content: some View {
        VStack(spacing: Space.l) {
            Image(systemName: "lock")
                .font(.largeTitle)
                .foregroundStyle(Ink.secondary)
                .accessibilityHidden(true)
            Text(AppLockWording.title)
                .font(DashFont.body.weight(.semibold))
                .foregroundStyle(Ink.primary)
                .accessibilityAddTraits(.isHeader)
            if let line = AppLockWording.line(answer) {
                Text(line)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.center)
            }
            Button(action: unlock) {
                Text(AppLockWording.button).foregroundStyle(Ink.onProminent)
            }
            .buttonStyle(.borderedProminent)
            .tint(Surface.prominent)
            .controlSize(.large)
        }
        .padding(Space.xl)
    }
}

/// The switch in Ring tab > Settings > Display. It moves only once iOS confirmed the owner.
struct AppLockRow: View {
    @ObservedObject private var lock = AppLock.shared

    var body: some View {
        Toggle(AppLockWording.switchTitle, isOn: Binding(get: { lock.isOn }, set: { lock.setOn($0) }))
            .tint(Status.good)
            .settingNote(AppLockWording.switchNote)
        if let message = lock.message {
            Text(message).foregroundStyle(Status.fairInk)
        }
    }
}
