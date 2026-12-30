import RingDiaryCore
import SwiftUI

/// The Ambient look's backdrop for the top of Today (`AmbientLook`, RingDiaryCore): a faint tint that
/// fades down the card. It sits over the card at a few percent between the card's fill and its text (never
/// over a label), takes no taps and is hidden from VoiceOver: decoration only, and every state it shows is
/// also in the words on the card. It never moves (no animation), and with Increase Contrast on it is left out.
struct AmbientBackdrop: View {
    let mood: AmbientLook.Mood
    @Environment(\.colorSchemeContrast) private var contrast

    /// One hue per mood, the same in light and dark; the opacities below keep text contrast.
    private var tint: Color {
        switch mood {
        case .warm: return Color(light: 0xE9A23B, dark: 0xF0B45A)
        case .calm: return Color(light: 0x5B8DEF, dark: 0x7FA6F5)
        case .soft: return Color(light: 0x8FB09C, dark: 0x8FB09C)
        case .evening: return Color(light: 0x6C63C7, dark: 0x8C84E0)
        }
    }

    /// The tint's strongest point, the card's top edge: faint enough that Ink.secondary text keeps 4.5:1 over
    /// it (tests/test_ambient_look.py does the sum).
    static let gradientTop = 0.09

    var body: some View {
        if contrast != .increased {
            LinearGradient(colors: [tint.opacity(Self.gradientTop), tint.opacity(0.02), tint.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .frame(maxHeight: 320)
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
