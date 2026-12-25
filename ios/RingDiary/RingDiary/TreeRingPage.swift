import RingDiaryCore
import RingKit
import SwiftUI
import UIKit

/// The last card on Trends: a way to the Tree Ring picture (docs/IPHONE.md, "Your tree ring"). It holds no reading, so
/// Privacy mode has nothing to cover here; the page behind it covers the picture.
struct TreeRingCard: View {
    @EnvironmentObject var model: SummaryModel
    @State private var demoOpen = false

    var body: some View {
        DashCard(title: TreeRingWording.title) {
            NavigationLink {
                TreeRingPage()
            } label: {
                HStack {
                    Label(TreeRingWording.open, systemImage: "circle.circle")
                    Spacer(minLength: Space.s)
                    Image(systemName: "chevron.right")
                        .foregroundStyle(Ink.secondary)
                        .accessibilityHidden(true)
                }
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .navigationDestination(isPresented: $demoOpen) { TreeRingPage() }
        .task {
            // Sample mode only: opens the page by itself, for a screenshot.
            guard model.isDemo, model.demoScreen == "tree-ring" else { return }
            demoOpen = true
        }
    }
}

/// The picture, what it shows, and sharing it. It is drawn when the page opens and kept only in memory.
struct TreeRingPage: View {
    @EnvironmentObject var ring: RingSyncModel
    @EnvironmentObject var model: SummaryModel
    /// Privacy mode (P2): the picture is covered and can't be shared until it is off.
    @AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false
    @State private var state = Drawing.reading
    @State private var asking = false
    @State private var notConfirmed = false
    /// The picture while the share sheet is open.
    @State private var sharing: UIImage?
    @State private var gone = false

    private enum Drawing {
        case reading, early(Int), failed
        case done(TreeRing, square: UIImage, tall: UIImage)
    }

    /// Drawn again after a sync, and when a sync that was in the way ends.
    private struct LoadKey: Equatable {
        let version: Int
        let syncing: Bool
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                picture
                    .privacyCover(privacyMode)
                Text(TreeRingWording.explanation)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if case .done(_, let square, let tall) = state, !privacyMode {
                    share(square, TreeRingWording.share)
                    share(tall, TreeRingWording.shareTall)
                    if notConfirmed {
                        Text(AppLockWording.notShared).font(DashFont.body).foregroundStyle(Status.fairInk)
                    }
                }
                Text(TreeRingWording.privacy)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, Space.l)
            .padding(.bottom, Space.xxl + Space.xl)
        }
        .dashPage()
        .navigationTitle(TreeRingWording.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: LoadKey(version: ring.phoneDataVersion, syncing: ring.isSyncing)) { await load() }
        .onAppear { gone = false }
        .onDisappear { gone = true }
        .sheet(isPresented: Binding(get: { sharing != nil }, set: { if !$0 { sharing = nil } })) {
            if let sharing { ShareSheet(items: [SharedPicture(sharing, title: TreeRingWording.title)]) { self.sharing = nil }.ignoresSafeArea() }
        }
    }

    @ViewBuilder private var picture: some View {
        switch state {
        case .reading:
            HStack(spacing: Space.s) {
                ProgressView()
                Text(TreeRingWording.reading).font(DashFont.body).foregroundStyle(Ink.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 200)
        case .early(let nights):
            EmptyState(TreeRingWording.early(nights), symbol: "circle.circle")
        case .failed:
            EmptyState(TreeRingWording.failed, symbol: "circle.circle")
        case .done(let tree, let square, _):
            Image(uiImage: square)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .accessibilityElement()
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel(TreeRingWording.spoken(tree))
        }
    }

    private func share(_ image: UIImage, _ title: String) -> some View {
        Button {
            asking = true
            notConfirmed = false
            Task {
                let answer = await DeviceOwner.confirm(AppLockWording.sharePictureReason) { !gone && !privacyMode }
                asking = false
                notConfirmed = answer == .notConfirmed
                if answer == .goAhead { sharing = image }
            }
        } label: {
            Label(title, systemImage: "square.and.arrow.up")
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
                .frame(minHeight: 44)
        }
        .disabled(asking)
    }

    private func load() async {
        guard let store = ring.dashboardStore else { state = .failed; return }
        let now = DashboardDates.fixedNow ?? Date()
        guard let iso = DashboardDates.wallDay(now), var end = RingDay(iso: iso) else { state = .failed; return }
        let tags = model.isDemo ? DayTagLog() : (DayTagStore.read().shownLog ?? DayTagLog())
        // A month at a time, so that the other pages don't wait for a whole year.
        var nights: [TreeNight] = []
        do {
            var left = TreeRing.maximumNights
            while left > 0 {
                let count = min(30, left)
                nights += try await store.treeNights(through: end, count: count)
                try Task.checkCancellation()
                guard let before = end.adding(days: -count) else { break }
                end = before
                left -= count
            }
        } catch is CancellationError {
            return
        } catch PhoneRingStore.StoreError.busy {
            return   // a sync is running: `LoadKey` starts this again when it ends
        } catch {
            if case .done = state { return }
            state = .failed
            return
        }
        for i in nights.indices {
            // A day's tags go with the night after it.
            guard let before = RingDay(iso: nights[i].iso)?.adding(days: -1)?.iso else { continue }
            nights[i].travel = tags.tags(on: before).contains(.travel)
        }
        guard let tree = TreeRing(nights) else {
            state = .early(nights.filter { ($0.asleep ?? 0) > 0 }.count)
            return
        }
        let images = await Task.detached(priority: .userInitiated) {
            (TreeRingPicture.draw(tree, size: CGSize(width: 1200, height: 1200)),
             TreeRingPicture.draw(tree, size: CGSize(width: 1290, height: 2796)))
        }.value
        guard !Task.isCancelled else { return }
        state = .done(tree, square: images.0, tall: images.1)
    }
}

/// Draws a `TreeRing` as a slice of wood. No text and no reading goes into the picture.
enum TreeRingPicture {
    private static let wood: [[CGFloat]] = [[126, 74, 44], [176, 112, 62], [205, 148, 88], [226, 184, 124]]

    private static func color(_ c: [CGFloat], _ alpha: CGFloat = 1) -> UIColor {
        UIColor(red: c[0] / 255, green: c[1] / 255, blue: c[2] / 255, alpha: alpha)
    }

    private static func mix(_ a: [CGFloat], _ b: [CGFloat], _ t: CGFloat) -> [CGFloat] {
        zip(a, b).map { $0 + ($1 - $0) * t }
    }

    private static func wood(at shade: Double) -> UIColor {
        let place = CGFloat(min(0.9999, max(0, shade))) * CGFloat(wood.count - 1)
        let k = Int(place)
        return color(mix(wood[k], wood[k + 1], place - CGFloat(k)))
    }

    static func draw(_ tree: TreeRing, size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let radius = min(size.width, size.height) * 0.42
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let unit = radius / 600
        let lines = tree.outlines()

        func path(_ line: [TreeRing.Point]) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: line.map {
                CGPoint(x: center.x + CGFloat($0.x) * radius, y: center.y + CGFloat($0.y) * radius)
            })
            path.closeSubpath()
            return path
        }

        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let g = context.cgContext
            let paper = [color([239, 228, 210]).cgColor, color([226, 210, 184]).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: paper as CFArray, locations: nil) {
                g.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                     endRadius: hypot(size.width, size.height) * 0.6, options: .drawsAfterEndLocation)
            }
            g.setLineJoin(.round)

            // The bark, with a soft shadow on the paper.
            if let outer = lines.last {
                g.saveGState()
                g.setShadow(offset: CGSize(width: 0, height: 14 * unit), blur: 40 * unit, color: color([60, 35, 15], 0.35).cgColor)
                g.addPath(path(outer))
                g.setFillColor(color([62, 38, 26]).cgColor)
                g.setStrokeColor(color([62, 38, 26]).cgColor)
                g.setLineWidth(26 * unit)
                g.drawPath(using: .fillStroke)
                g.restoreGState()
            }
            // From the bark inwards: each ring covers all but the edge of the one outside it.
            for (ring, line) in zip(tree.rings, lines).reversed() {
                g.addPath(path(line))
                g.setFillColor(wood(at: ring.shade).cgColor)
                g.setStrokeColor(color([74, 40, 22], 0.28 + 0.4 * (1 - CGFloat(ring.shade))).cgColor)
                g.setLineWidth(max(0.5 * unit, min(CGFloat(ring.width) * radius * 0.35, 3 * unit)))
                g.drawPath(using: .fillStroke)
            }
            for knot in tree.knots {
                g.saveGState()
                let r = CGFloat(knot.radius) * radius, size = CGFloat(knot.size) * radius
                g.translateBy(x: center.x + CGFloat(cos(knot.angle)) * r, y: center.y + CGFloat(sin(knot.angle)) * r)
                g.rotate(by: CGFloat(knot.angle))
                g.setStrokeColor(color([50, 26, 14], 0.6).cgColor)
                g.setLineWidth(unit)
                for k in (1...6).reversed() {
                    let w = size * 0.13 * CGFloat(k), h = size * 0.17 * CGFloat(k)
                    g.addEllipse(in: CGRect(x: -w, y: -h, width: 2 * w, height: 2 * h))
                    g.setFillColor(color(mix([64, 34, 20], [150, 92, 52], CGFloat(k) / 6)).cgColor)
                    g.drawPath(using: .fillStroke)
                }
                g.restoreGState()
            }
        }
    }
}
