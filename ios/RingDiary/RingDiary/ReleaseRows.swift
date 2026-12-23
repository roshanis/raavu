import RingDiaryCore
import SwiftUI

/// About's first rows: the version and build, when it was released, and what is new in it.
struct ReleaseRows: View {
    private let versions = SetupCheck.Versions(info: Bundle.main.infoDictionary, system: "", machine: "")

    var body: some View {
        ValueRow(ReleaseNotes.versionLabel, value: ReleaseNotes.versionText(app: versions.app, build: versions.build))
            .monospacedDigit()
            .id("about")
        if let notes = ReleaseNotes.shown(appVersion: versions.app) {
            if let day = notes.dayText() {
                ValueRow(ReleaseNotes.releasedLabel, value: day)
            }
            VStack(alignment: .leading, spacing: Space.s) {
                Text(ReleaseNotes.changesTitle)
                    .fontWeight(.semibold)
                    .accessibilityAddTraits(.isHeader)
                ForEach(notes.changes, id: \.self) { change in
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Text("•").foregroundStyle(Ink.secondary).accessibilityHidden(true)
                        Text(change).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
