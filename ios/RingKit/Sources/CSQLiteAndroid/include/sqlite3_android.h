// Public C header for CSQLiteAndroid (Android builds only).
// Android builds fetch the unmodified official SQLite 3.55.0 amalgamation into ../vendor/
// via android/scripts/fetch-sqlite.sh (SHA-256 verified, gitignored).
// Apple platforms import SQLite3; Linux imports CSQLite (system libsqlite3-dev).
#if defined(__ANDROID__)
#if !__has_include("../vendor/sqlite3.h")
#error "SQLite amalgamation missing: run android/scripts/fetch-sqlite.sh before building for Android."
#endif
#include "../vendor/sqlite3.h"
#endif
