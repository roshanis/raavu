import RingDiaryCore
import SwiftUI
import UIKit

/// Help and feedback in Settings: Check setup, and how to reach us (`HelpWording`).
///
/// Check setup (#129) is one button that checks the ring, its overnight logging, the last sync, the phone's database
/// and Your backups, then lists each as OK, Check or Problem. "Send the result" opens the exact text with
/// Copy and Share under it, so nobody sends a text they haven't been shown. The lines come from
/// `SetupCheck` and hold no readings, ring names or ids, so the result can be sent when asking for help.
/// It sends nothing to the ring and starts no sync. No status colour: a small symbol per line.
///
/// The two links are handed to the mail app and the browser by a tap; Raavu has no network code of its own (promise P1).
struct HelpSection: View {
    @EnvironmentObject var ring: RingSyncModel
    @State private var panel = SetupCheck.Panel()
    @State private var checkedBefore = false

    var body: some View {
        Section {
            Button {
                panel.begin()
                Task {
                    panel.finish(await ring.setupCheck(now: Date()))
                    checkedBefore = true
                }
            } label: {
                Label(checkedBefore ? "Check again" : "Check setup", systemImage: "checklist")
            }
            .disabled(panel.checking)
            .id("help")
            if let lines = panel.lines {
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
                DisclosureGroup("Send the result") {
                    Text(report)
                        .font(DashFont.caption.monospaced())
                        .foregroundStyle(Ink.secondary)
                        .textSelection(.enabled)
                    Button {
                        if let text = panel.copy(versions: Self.versions) { UIPasteboard.general.string = text }
                    } label: {
                        Label(panel.copied ? "Copied" : "Copy the result",
                              systemImage: panel.copied ? "checkmark" : "doc.on.doc")
                    }
                    ShareLink(item: report) {
                        Label("Share the result", systemImage: "square.and.arrow.up")
                    }
                }
            }
            link(HelpWording.emailTitle, HelpWording.email, symbol: "envelope", to: HelpWording.emailLink)
            link(HelpWording.websiteTitle, HelpWording.website, symbol: "safari", to: HelpWording.websiteLink)
        } header: {
            Text(HelpWording.title).foregroundStyle(Ink.secondary)
        } footer: {
            Text(HelpWording.footer)
        }
        .font(DashFont.body)
        .listRowBackground(Surface.card)
    }

    /// The address stands under the name: it can be read, and typed elsewhere, on an iPhone without a mail app.
    private func link(_ title: String, _ address: String, symbol: String, to url: URL) -> some View {
        Link(destination: url) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(address).font(DashFont.caption).foregroundStyle(Ink.secondary)
                }
            } icon: {
                Image(systemName: symbol)
            }
        }
        .accessibilityLabel("\(title), \(address)")
    }

    /// The app's version and build, iOS, and the kind of iPhone (`utsname.machine`, "iPhone16,2").
    static var versions: SetupCheck.Versions {
        var name = utsname()
        uname(&name)
        let model = withUnsafeBytes(of: &name.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return SetupCheck.Versions(info: Bundle.main.infoDictionary, system: UIDevice.current.systemVersion,
                                   machine: model)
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
