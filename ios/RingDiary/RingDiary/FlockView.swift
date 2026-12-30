import RingDiaryCore
import SwiftUI

/// A flock of starlings that gathers into a shape (`Flock`, RingDiaryCore, says where every bird is and when it moves; this
/// only draws them). A picture and nothing more: what it stands for is always written beside it.
struct FlockView: View {
    let shape: Flock.Shape
    /// The birds' colours: with `Flock.Shape.arcs` one for each ring, from the outside in.
    let colors: [Color]
    /// Towards the shape, or loose for as long as something is still going on.
    let gathers: Bool
    /// They show themselves as a flock for this long first, in seconds. At 0, a shape that is there when the screen opens
    /// shows finished.
    var fliesFirst: Double = 0
    var count = 3_600
    /// The picture's width over its height, about: a wide one gives the loose flock more room.
    var wide: Double = 1.3

    @State private var drawn = Drawn()
    @State private var goes = false
    @State private var done = false
    @State private var fresh = true
    @State private var inSight = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appCovered) private var appCovered

    var body: some View {
        let motion = Flock.motion(reduceMotion: reduceMotion, lowPower: PowerMode.shared.isLow,
                                  seen: inSight && scenePhase == .active && !appCovered, done: done)
        // Still pictures show what the birds are on their way to.
        let gathering = motion == .still ? gathers : goes
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: motion != .flying)) { context in
            Canvas { canvas, size in
                let flock = drawn.flock(at: context.date, motion: motion, gathering: gathering) {
                    let settled = gathers && fliesFirst <= 0
                    var new = Flock(count: count, shape: shape, tints: colors.count, wide: wide)
                    if settled { new.settle(gathered: true) }
                    return new
                }
                Self.draw(flock.birds, colors: colors, on: canvas, size: size)
            }
        }
        .onSight(ofShare: 0.05) { inSight = $0 }
        .task(id: gathers) {
            // A shape that stands is only drawn once: it was there when the screen opened, or the screen comes back to it.
            let stands = gathers && (fresh ? fliesFirst <= 0 : goes && done)
            fresh = false
            done = stands
            if stands { return goes = true }
            guard gathers else { return goes = false }
            if !goes, fliesFirst > 0 {
                try? await Task.sleep(for: .seconds(fliesFirst))
                if Task.isCancelled { return }
            }
            goes = true
            // Nothing is drawn any more once the shape stands.
            try? await Task.sleep(for: .seconds(Flock.gatherSeconds + Flock.settleSeconds))
            if Task.isCancelled { return }
            drawn.finish()
            done = true
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// All birds of one colour that look the same in one stroke.
    static func draw(_ birds: [Flock.Bird], colors: [Color], on canvas: GraphicsContext, size: CGSize) {
        let unit = min(size.width, size.height) / 2, middle = CGPoint(x: size.width / 2, y: size.height / 2)
        let looks = Flock.Bird.Look.allCases
        var paths = [Path](repeating: Path(), count: colors.count * looks.count)
        for bird in birds where bird.tint < colors.count {
            let speed = max(hypot(bird.vx, bird.vy) * unit, 0.001)
            // A stroke behind the bird, longer the faster it flies. A bird that comes to rest becomes a dot little by little.
            let back = min(2.6, 0.8 * min(1, speed / 6) + speed * 0.016) / speed * unit
            let at = CGPoint(x: middle.x + bird.x * unit, y: middle.y + bird.y * unit)
            let path = bird.tint * looks.count + bird.look.rawValue
            paths[path].move(to: at)
            // A bird that stands still is a dot, and a line without length may not be drawn at all.
            paths[path].addLine(to: CGPoint(x: at.x - bird.vx * back - 0.01, y: at.y - bird.vy * back))
        }
        for (i, color) in colors.enumerated() {
            for look in looks {
                let (opacity, width) = switch look {
                case .far: (0.5, 0.85)
                case .near: (0.9, 1.0)
                case .turning: (1.0, 1.35)
                }
                canvas.stroke(paths[i * looks.count + look.rawValue], with: .color(color.opacity(opacity)),
                              style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
        }
    }

    /// The flock between two pictures. Not `@Observable`: the timeline asks for each picture, a changed bird doesn't.
    private final class Drawn {
        private var flock: Flock?
        private var last: Date?
        private var stands = false

        func flock(at date: Date, motion: Flock.Motion, gathering: Bool, new: () -> Flock) -> Flock {
            var now = flock ?? new()
            if flock == nil, stands { now.settle(gathered: true) }
            flock = nil   // the only copy, so that no bird is copied
            switch motion {
            case .flying: now.fly(last.map { date.timeIntervalSince($0) } ?? 0, gathering: gathering)
            case .held: break
            case .still: now.settle(gathered: gathering)
            }
            last = motion == .flying ? date : nil
            flock = now
            return now
        }

        /// The shape as it stands from now on, also after the app was away on the way there, or App lock's cover hid all of it.
        func finish() {
            stands = true
            flock?.settle(gathered: true)
        }
    }
}

/// The starlings around a score, as they stand once they have landed. One picture without a clock: SwiftUI draws it again when
/// the score or the look changes, not while the page scrolls.
struct StandingFlock: View {
    let score: Int
    let color: Color
    /// How tall and wide the picture of a ring around a score is.
    static let height: CGFloat = 220

    var body: some View {
        Canvas { canvas, size in
            FlockView.draw(Flock.standing(around: score).birds, colors: [color], on: canvas, size: size)
        }
        .frame(width: Self.height, height: Self.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Low Power Mode, watched: a view that reads it is drawn again when it is turned on or off.
@MainActor @Observable final class PowerMode {
    static let shared = PowerMode()
    private(set) var isLow = ProcessInfo.processInfo.isLowPowerModeEnabled

    private init() {
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PowerMode.shared.isLow = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
    }
}

extension View {
    /// Tells whether at least this share of the view's height is inside its scroll view, first of all when it has its place.
    /// Outside of any scroll view it is always seen.
    func onSight(ofShare share: Double, _ tell: @escaping (Bool) -> Void) -> some View {
        onGeometryChange(for: Bool.self) { view in
            guard let window = view.bounds(of: .scrollView(axis: .vertical)) else { return true }
            let frame = view.frame(in: .scrollView(axis: .vertical))
            let seen = frame.intersection(CGRect(origin: .zero, size: window.size))
            return !seen.isNull && seen.height > 0 && seen.height >= share * frame.height
        } action: { tell($0) }
    }
}
