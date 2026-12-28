import RingDiaryCore
import SwiftUI

/// The shower of sparkles over the Activity card on a day well past its step target. When it plays and where each
/// sparkle is come from `SparkleShower` (RingDiaryCore); this only draws them, inside the card's own shape.
struct SparkleShowerView: View {
    let start: Date
    /// Sample mode only: one moment, in seconds after the start, held still for a picture.
    var heldAt: Double? = nil
    @Environment(\.colorScheme) private var colorScheme

    /// The Activity card's own colour, and a second one beside it: its ink, or a paler gold on a dark card, where the
    /// ink is the same colour.
    private var colors: [Color] {
        [Metric.activity, colorScheme == .dark ? Metric.activity.mix(with: .white, by: 0.45) : Metric.activityInk]
    }

    var body: some View {
        Group {
            if let heldAt {
                drawing(at: heldAt)
            } else {
                TimelineView(.animation) { context in
                    drawing(at: context.date.timeIntervalSince(start))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawing(at elapsed: Double) -> some View {
        let colors = self.colors
        return Canvas { canvas, size in
            for sparkle in SparkleShower.sparkles(at: elapsed) {
                var one = canvas
                one.opacity = sparkle.opacity
                one.translateBy(x: CGFloat(sparkle.x) * size.width, y: CGFloat(sparkle.y) * size.height)
                one.rotate(by: .degrees(sparkle.turn))
                one.fill(Self.star(radius: CGFloat(sparkle.size / 2)),
                         with: .color(colors[sparkle.tint]))
            }
        }
    }

    /// A star with four points around (0, 0).
    private static func star(radius: CGFloat) -> Path {
        let waist = radius * 0.12
        var path = Path()
        path.move(to: CGPoint(x: 0, y: -radius))
        path.addQuadCurve(to: CGPoint(x: radius, y: 0), control: CGPoint(x: waist, y: -waist))
        path.addQuadCurve(to: CGPoint(x: 0, y: radius), control: CGPoint(x: waist, y: waist))
        path.addQuadCurve(to: CGPoint(x: -radius, y: 0), control: CGPoint(x: -waist, y: waist))
        path.addQuadCurve(to: CGPoint(x: 0, y: -radius), control: CGPoint(x: -waist, y: -waist))
        path.closeSubpath()
        return path
    }
}
