#!/usr/bin/env bash
# Downloads the official SQLite amalgamation (3.55.0) for Android builds only,
# verifies exact SHA-256 checksums for both the zip archive and extracted sqlite3.c / sqlite3.h,
# fails loudly on any mismatch, and places the unmodified files in the gitignored vendor folder.
#
# Always uses the pinned URL, checksums, and repo vendor path (no environment overrides).
# iPhone, Mac, and Linux builds do not need this script.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
SQLITE_VERSION="3.55.0"
SQLITE_URL="https://www.sqlite.org/2026/sqlite-amalgamation-3550000.zip"
SQLITE_ZIP_SHA256="c3408626159420e3096ff78825648787eb92e3e1250ecbae1ea096cfeb1fd782"
SQLITE_C_SHA256="d16663a4682aed21b2e595c68d94758b94c1efba655636093cf18f12b4c1df5a"
SQLITE_H_SHA256="40f64c4288bb9ec835d5f8926bfcbb610e715af625d4041a4d82beaaa3945ed6"
OUT_DIR="$REPO_ROOT/ios/RingKit/Sources/CSQLiteAndroid/vendor"

sha256_of() {
    local file="$1"
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$file" | awk '{print $1}'
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$file" | awk '{print $1}'
    else
        echo "ERROR: neither shasum nor sha256sum is available." >&2
        return 1
    fi
}

verify_file() {
    local file="$1"
    local expected="$2"
    local label="$3"
    if [ ! -f "$file" ]; then
        echo "ERROR: missing $label at $file" >&2
        return 1
    fi
    local actual
    actual="$(sha256_of "$file")"
    if [ "$actual" != "$expected" ]; then
        echo "ERROR: SHA-256 mismatch for $label: expected $expected, got $actual" >&2
        return 1
    fi
}

check_target_paths() {
    if [ -e "$OUT_DIR" ] && [ ! -d "$OUT_DIR" ]; then
        echo "ERROR: SQLite vendor path $OUT_DIR exists and is not a directory." >&2
        exit 1
    fi
    for target in "$OUT_DIR/sqlite3.c" "$OUT_DIR/sqlite3.h"; do
        if [ -d "$target" ]; then
            echo "ERROR: target SQLite path $target is a directory." >&2
            exit 1
        fi
    done
}

check_target_paths

# Fast path: skip download if already present and verified.
if [ -f "$OUT_DIR/sqlite3.c" ] && [ -f "$OUT_DIR/sqlite3.h" ]; then
    if [ "$(sha256_of "$OUT_DIR/sqlite3.c")" = "$SQLITE_C_SHA256" ] \
        && [ "$(sha256_of "$OUT_DIR/sqlite3.h")" = "$SQLITE_H_SHA256" ]; then
        echo "SQLite $SQLITE_VERSION amalgamation already verified in $OUT_DIR"
        exit 0
    fi
    echo "Existing SQLite files in $OUT_DIR did not match pinned SHA-256; re-fetching..." >&2
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/raavu-sqlite.XXXXXX")"
TMP_C="$OUT_DIR/sqlite3.c.tmp.$$"
TMP_H="$OUT_DIR/sqlite3.h.tmp.$$"
CLEANED_UP=0

cleanup() {
    if [ "$CLEANED_UP" -eq 0 ]; then
        CLEANED_UP=1
        rm -f "$TMP_C" "$TMP_H"
        rm -rf "$TMP_DIR"
    fi
}

on_signal() {
    local exit_code="$1"
    trap - HUP INT TERM
    cleanup
    exit "$exit_code"
}

trap cleanup EXIT
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

ZIP_FILE="$TMP_DIR/sqlite-amalgamation.zip"
echo "Downloading SQLite $SQLITE_VERSION amalgamation from $SQLITE_URL..."
curl -fsSL -o "$ZIP_FILE" "$SQLITE_URL"

verify_file "$ZIP_FILE" "$SQLITE_ZIP_SHA256" "sqlite-amalgamation zip"

EXTRACT_DIR="$TMP_DIR/extracted"
mkdir -p "$EXTRACT_DIR"
unzip -q "$ZIP_FILE" -d "$EXTRACT_DIR"

EXTRACTED_C="$(find "$EXTRACT_DIR" -maxdepth 2 -name 'sqlite3.c' -type f | head -n 1)"
EXTRACTED_H="$(find "$EXTRACT_DIR" -maxdepth 2 -name 'sqlite3.h' -type f | head -n 1)"

verify_file "${EXTRACTED_C:-}" "$SQLITE_C_SHA256" "sqlite3.c"
verify_file "${EXTRACTED_H:-}" "$SQLITE_H_SHA256" "sqlite3.h"

check_target_paths
mkdir -p "$OUT_DIR"
cp "$EXTRACTED_C" "$TMP_C"
cp "$EXTRACTED_H" "$TMP_H"
mv "$TMP_C" "$OUT_DIR/sqlite3.c"
mv "$TMP_H" "$OUT_DIR/sqlite3.h"

echo "Verified and installed SQLite $SQLITE_VERSION amalgamation in $OUT_DIR"
