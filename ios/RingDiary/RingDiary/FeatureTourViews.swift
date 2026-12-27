import RingDiaryCore
import SwiftUI

/// One thing Raavu can do: its symbol, its name and one line; in the list and in "New in Raavu" also where to find it.
struct FeatureRow: View {
    let feature: Feature
    var showsPlace = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var column: CGFloat = 28

    var body: some View {
        // At accessibility sizes the symbol stands above the words, which need the whole width.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Space.m))
        layout {
            Image(systemName: feature.symbol)
                .foregroundStyle(Ink.secondary)
                .frame(width: typeSize.isAccessibilitySize ? nil : column)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title).font(DashFont.body.weight(.semibold)).foregroundStyle(Ink.primary)
                Text(feature.line).font(DashFont.body).foregroundStyle(Ink.secondary)
                if showsPlace {
                    Text(feature.place).font(.footnote).foregroundStyle(Ink.secondary).padding(.top, 2)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Ring tab > Settings > About > What Raavu can do: the whole list, at any time.
struct FeatureListPage: View {
    var body: some View {
        List {
            ForEach(FeatureTour.pages) { page in
                Section {
                    ForEach(page.features) { FeatureRow(feature: $0, showsPlace: true) }
                } header: {
                    Text(page.title).foregroundStyle(Ink.secondary)
                }
                .listRowBackground(Surface.card)
            }
        }
        .groupedPage()
        .navigationTitle(FeatureTour.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// "New in Raavu": what an update brought, once, for people who use Raavu already.
struct FeatureNewsSheet: View {
    let features: [Feature]
    /// Called once the page can be read, not when it is closed: an app that ends while it is open doesn't show it again.
    let shown: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var lock = AppLock.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(features) { FeatureRow(feature: $0, showsPlace: true) }
                }
                .listRowBackground(Surface.card)
                Section {
                    NavigationLink(FeatureTour.seeAll) { FeatureListPage() }
                } footer: {
                    Text(FeatureTour.staysIn).foregroundStyle(Ink.secondary)
                }
                .listRowBackground(Surface.card)
            }
            .groupedPage()
            .navigationTitle(FeatureTour.newsTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        // Not behind App lock's cover, and not while the app is in the background.
        .onChange(of: scenePhase == .active && lock.cover == .none, initial: true) { _, canBeRead in
            if canBeRead { shown() }
        }
    }
}
