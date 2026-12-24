// RingStore: the phone's SQLite database (schema, additive migrations, the no-delete guard, queries).
// Source of truth: store.py. Entry point: `RingDatabase`.
import RingTime

public enum RingStoreModule {
    /// The linked SQLite library's version, e.g. "3.45.1". Proves the SQLite link on every platform.
    public static var sqliteVersion: String { SQLiteConnection.libraryVersion }
}
