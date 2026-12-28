// Official SQLite 3.55.0 amalgamation, compiled for Android only.
// Fetched unmodified from https://www.sqlite.org/2026/sqlite-amalgamation-3550000.zip
// into ./vendor/ by android/scripts/fetch-sqlite.sh with SHA-256 verification (gitignored).
// On Apple platforms RingStore imports SQLite3; on Linux it links system libsqlite3.
#if defined(__ANDROID__)
#if !__has_include("vendor/sqlite3.c")
#error "SQLite amalgamation missing: run android/scripts/fetch-sqlite.sh before building for Android."
#endif
#define SQLITE_THREADSAFE 1
#define SQLITE_TEMP_STORE 2
#define SQLITE_DEFAULT_MEMSTATUS 0
#define SQLITE_DQS 0
#define SQLITE_OMIT_LOAD_EXTENSION 1
#define SQLITE_USE_URI 1
#include "vendor/sqlite3.c"
#endif
