import RingDiaryCore
import SwiftUI

/// One of Today's cards under the scores, folded to one line until tapped (`CardFolding`, RingDiaryCore).
/// Folded: the card's name, its headline value where it has one, and a chevron, as one button. Open: the
/// card itself, unchanged, with "Show less" under it. With folding turned off (Ring tab > Settings > Display) or in
/// sample mode (`alwaysOpen`, so screenshots show every card) the card is simply shown.
struct FoldCard<Content: View>: View {
    let key: String
    var summary: String? = nil
    var alwaysOpen = false
    @ViewBuilder let content: () -> Content
    @AppStorage(CardFolding.enabledKey) private var folding = true
    @AppStorage(CardFolding.openKey) private var stored = ""
    @State private var feedbackCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Privacy mode covers the page with placeholders: VoiceOver must not read the value it hides.
    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.dynamicTypeSize) private var typeSize

    private var spokenSummary: String? { redactionReasons.contains(.placeholder) ? nil : summary }

    private var chevron: some View {
        Image(systemName: "chevron.down")
            .imageScale(.small)
            .foregroundStyle(Ink.secondary)
            .accessibilityHidden(true)
    }

    private func toggle() {
        feedbackCount &+= 1
        if reduceMotion {
            stored = CardFolding.toggled(key, stored: stored)
        } else {
            withAnimation(.easeInOut(duration: 0.25)) { stored = CardFolding.toggled(key, stored: stored) }
        }
    }

    var body: some View {
        if alwaysOpen || !folding {
            content()
        } else {
            VStack(spacing: 0) {
                if CardFolding.isOpen(key, stored: stored) {
                    VStack(spacing: Space.s) {
                        content()
                        Button(action: toggle) {
                            HStack(spacing: 4) {
                                Text(CardFolding.showLess)
                                Image(systemName: "chevron.up").imageScale(.small).accessibilityHidden(true)
                            }
                            .font(DashFont.caption)
                            .foregroundStyle(Ink.secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(CardFolding.showLess), \(CardFolding.title(key))")
                    }
                } else {
                    Button(action: toggle) {
                        Group {
                            if typeSize.isAccessibilitySize {
                                // The largest text sizes: the value goes under the name, so neither is squeezed.
                                HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(CardFolding.title(key))
                                            .font(DashFont.body.weight(.semibold))
                                            .foregroundStyle(Ink.primary)
                                        if let summary {
                                            Text(summary)
                                                .font(DashFont.body.monospacedDigit())
                                                .foregroundStyle(Ink.secondary)
                                        }
                                    }
                                    Spacer(minLength: Space.s)
                                    chevron
                                }
                            } else {
                                HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                                    Text(CardFolding.title(key))
                                        .font(DashFont.body.weight(.semibold))
                                        .foregroundStyle(Ink.primary)
                                    Spacer(minLength: Space.s)
                                    if let summary {
                                        Text(summary)
                                            .font(DashFont.body.monospacedDigit())
                                            .foregroundStyle(Ink.secondary)
                                            .lineLimit(1)
                                    }
                                    chevron
                                }
                            }
                        }
                        .dashCard()
                        .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(CardFolding.spoken(key: key, summary: spokenSummary))
                    .accessibilityHint(CardFolding.openHint)
                    .accessibilityAddTraits(.isButton)
                }
            }
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.45), trigger: feedbackCount)
        }
    }
}
