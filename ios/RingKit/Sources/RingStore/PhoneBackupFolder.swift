// RingStore: whose folder is this? The check the app runs on the folder its owner chose for the
// phone's backups, when it is chosen and again before every backup. Pure: the app lists the folder,
// reads the marker file and passes both in.
//
// The marker "roshi-ring-backups.json" holds four keys and nothing else: the schema, the kind, this
// install's random owner number and a random number for the folder. No name, ring or device in it.
//
// Rules, in this order:
// 1. The Mac's backups folder (a Mac backup name, or today.json): refused, nothing is written.
// 2. A marker that is listed but not readable yet (still in iCloud): try again later, never "another owner".
// 3. No marker and no phone backups: ready; the marker is written before the first backup.
// 4. No marker, but phone backups: another install's folder.
// 5. A marker that does not decode, or has another schema or kind, or an empty number: another install's.
// 6. A marker with this install's owner number: ready, with the marker's folder number.
// 7. A marker with another owner number: another install's folder. It becomes this one's only when the person has opened a
//    copy in it and says so (`PhoneBackupAdoption`).
import Foundation

public enum PhoneBackupFolder {
    /// The marker file's name.
    public static let markerName = "roshi-ring-backups.json"
    /// The temporary name the marker has while it is written: the first of `markerTempNames`.
    public static let markerTempName = ".roshi-ring-backups.json.tmp"
    /// The marker's temporary name number `number`: 0 is `markerTempName`, then
    /// ".roshi-ring-backups.1.json.tmp" and so on. No random or identifying part.
    public static func numberedMarkerTempName(_ number: Int) -> String {
        number == 0 ? markerTempName : ".roshi-ring-backups.\(number).json.tmp"
    }
    /// Every temporary name the marker may be written under, in the order they are tried (as many as a
    /// copy has, `PhoneBackupName.moreTempNames` after the first).
    public static var markerTempNames: [String] {
        (0...PhoneBackupName.moreTempNames).map { numberedMarkerTempName($0) }
    }
    /// iCloud Drive's stand-in name for the marker.
    public static let markerPlaceholderName = ".roshi-ring-backups.json.icloud"
    /// The marker's `kind`.
    public static let markerKind = "roshi-ring-phone-backups"
    /// The marker's `schema`.
    public static let markerSchema = 1

    public struct Marker: Codable, Equatable, Sendable {
        public var schema: Int
        public var kind: String
        public var owner: String
        public var folder: String

        public init(schema: Int, kind: String, owner: String, folder: String) {
            self.schema = schema
            self.kind = kind
            self.owner = owner
            self.folder = folder
        }
    }

    /// What reading the marker gave.
    public enum MarkerRead: Equatable, Sendable {
        /// Neither the marker nor its stand-in is listed.
        case absent
        /// The marker is listed but could not be read (still downloading from iCloud).
        case notDownloaded
        /// The marker's bytes.
        case bytes(Data)
    }

    public enum Verdict: Equatable, Sendable {
        /// This install may write here. `writeMarker`: the folder has no marker yet, so the marker is
        /// written first (with a new folder number); otherwise `folder` is the marker's folder number.
        case ready(writeMarker: Bool, folder: String?)
        /// The Mac's backups folder.
        case macFolder
        /// Another phone's or an earlier install's backups.
        case otherOwner
        /// The marker could not be read yet.
        case notReadable
    }

    /// Whether a name says "this is the Mac's backups folder": a Mac backup (or its stand-in), or
    /// today.json (or its stand-in).
    static func isMacName(_ name: String) -> Bool {
        MacBackupName(name) != nil || name == "today.json" || name == ".today.json.icloud"
    }

    /// The folder check (rules 1 to 7 above). `names` is the folder's listing, `owner` this install's
    /// owner number.
    public static func verdict(names: [String], marker: MarkerRead, owner: String) -> Verdict {
        if names.contains(where: isMacName) { return .macFolder }
        switch marker {
        case .notDownloaded:
            return .notReadable
        case .absent:
            return PhoneBackupName.backups(in: names).isEmpty ? .ready(writeMarker: true, folder: nil) : .otherOwner
        case .bytes(let data):
            guard let m = Self.marker(data), !owner.isEmpty, m.owner == owner else { return .otherOwner }
            return .ready(writeMarker: false, folder: m.folder)
        }
    }

    /// The marker in `data`; nil when it does not decode, has another schema or kind, or an empty number.
    static func marker(_ data: Data) -> Marker? {
        guard let m = try? JSONDecoder().decode(Marker.self, from: data), m.schema == markerSchema,
              m.kind == markerKind, !m.owner.isEmpty, !m.folder.isEmpty else { return nil }
        return m
    }

    /// The marker's bytes: JSON with sorted keys and no spaces,
    /// {"folder":"…","kind":"roshi-ring-phone-backups","owner":"…","schema":1}.
    public static func markerData(owner: String, folder: String) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let marker = Marker(schema: markerSchema, kind: markerKind, owner: owner, folder: folder)
        // Encoding four plain fields cannot fail.
        return (try? encoder.encode(marker)) ?? Data()
    }
}
