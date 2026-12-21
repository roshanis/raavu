import RingDiaryCore
import SwiftUI
import UIKit

/// Ring tab > Settings > Setup check (#129): one button that checks the ring, the last sync, the phone's database
/// and Your backups, then lists each as OK, Check or Problem, with Copy and Share buttons and the
/// exact text they send. The lines come from
/// `SetupCheck` and hold no readings, ring names or ids, so the result can be sent when asking for help.
/// It sends nothing to the ring and starts no sync. No status colour: a small symbol per line.
struct SetupCheckSection: View {
    @EnvironmentObject var ring: RingSyncModel
    @State private var lines: [SetupCheck.Line]?
    @State private var checking = false
    @State private var copied = false

    var body: some View {
        Section {
            Button {
                checking = true
                copied = false
                Task {
                    lines = await ring.setupCheck(now: Date())
                    checking = false
                }
            } label: {
                Label(lines == nil ? "Check setup" : "Check again", systemImage: "checklist")
            }
            .disabled(checking)
            if let lines {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.name).foregroundStyle(Ink.primary)
                            Text(line.detail).font(DashFont.caption).foregroundStyle(Ink.secondary)
                        }
                    } icon: {
                        Image(systemName: Self.symbol(line.status)).foregroundStyle(Ink.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(Self.word(line.status)), \(line.name), \(line.detail)")
                }
                let report = SetupCheck.report(lines, versions: Self.versions)
                DisclosureGroup("The text that is sent") {
                    Text(report)
                        .font(DashFont.caption.monospaced())
                        .foregroundStyle(Ink.secondary)
                        .textSelection(.enabled)
                }
                Button {
                    UIPasteboard.general.string = report
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy the result", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                ShareLink(item: report) {
                    Label("Share the result", systemImage: "square.and.arrow.up")
                }
            }
        } header: {
            Text("Setup check").foregroundStyle(Ink.secondary)
        } footer: {
            Text("Shows no readings, names or ids, so you can send it when you ask for help. Nothing is sent until you do.")
        }
        .font(DashFont.body)
        .listRowBackground(Surface.card)
    }

    /// The app's version and build, iOS, and the kind of iPhone (`utsname.machine`, "iPhone16,2").
    static var versions: SetupCheck.Versions {
        let info = Bundle.main.infoDictionary
        var name = utsname()
        uname(&name)
        let model = withUnsafeBytes(of: &name.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return SetupCheck.Versions(app: info?["CFBundleShortVersionString"] as? String ?? "?",
                                   build: info?["CFBundleVersion"] as? String ?? "?",
                                   system: UIDevice.current.systemVersion, model: model)
    }

    static func symbol(_ status: SetupCheck.Status) -> String {
        switch status {
        case .ok: return "checkmark.circle"
        case .check: return "exclamationmark.circle"
        case .problem: return "xmark.octagon"
        }
    }

    static func word(_ status: SetupCheck.Status) -> String {
        switch status {
        case .ok: return "OK"
        case .check: return "Check"
        case .problem: return "Problem"
        }
    }
}
