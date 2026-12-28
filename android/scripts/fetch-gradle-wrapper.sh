#!/usr/bin/env bash
# Downloads the official Gradle 9.9.4 wrapper jar into the gitignored gradle/wrapper/ folder,
# verifies its pinned SHA-256 checksum, and fails loudly on any mismatch.
#
# Always uses the pinned URL, checksum, and wrapper path (no environment overrides).
# Keeping gradle-wrapper.jar out of git preserves tests/test_repo_privacy.py's promise P3 rule
# (no unreviewed tracked binaries).
set -euo pipefail

QUIET=0
if [ "${1:-}" = "--quiet" ]; then
    QUIET=1
fi

log() {
    if [ "$QUIET" -eq 0 ]; then
        echo "$@"
    fi
}

ANDROID_DIR="$(cd "$(dirname "$0")/.." && pwd -P)"
GRADLE_VERSION="9.9.4"
WRAPPER_URL="https://raw.githubusercontent.com/gradle/gradle/v9.9.4/gradle/wrapper/gradle-wrapper.jar"
WRAPPER_SHA256="621008afc4f5d59357fcf06ffa644dd5aade5e091bdc363742710445f73cdaf8"
OUT_PATH="$ANDROID_DIR/gradle/wrapper/gradle-wrapper.jar"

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

check_target_path() {
    local out_dir
    out_dir="$(dirname "$OUT_PATH")"
    if [ -e "$out_dir" ] && [ ! -d "$out_dir" ]; then
        echo "ERROR: Gradle wrapper parent path $out_dir exists and is not a directory." >&2
        exit 1
    fi
    if [ -d "$OUT_PATH" ]; then
        echo "ERROR: target Gradle wrapper path $OUT_PATH is a directory." >&2
        exit 1
    fi
}

check_target_path

# Fast path: skip download if already present and verified.
if [ -f "$OUT_PATH" ]; then
    if [ "$(sha256_of "$OUT_PATH")" = "$WRAPPER_SHA256" ]; then
        log "Gradle $GRADLE_VERSION wrapper jar already verified at $OUT_PATH"
        exit 0
    fi
    echo "Existing gradle-wrapper.jar at $OUT_PATH did not match pinned SHA-256; re-fetching..." >&2
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/raavu-gradle-wrapper.XXXXXX")"
TMP_STAGE="$OUT_PATH.tmp.$$"
CLEANED_UP=0

cleanup() {
    if [ "$CLEANED_UP" -eq 0 ]; then
        CLEANED_UP=1
        rm -f "$TMP_STAGE"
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

TMP_JAR="$TMP_DIR/gradle-wrapper.jar"
log "Downloading Gradle $GRADLE_VERSION wrapper jar from $WRAPPER_URL..."
curl -fsSL -o "$TMP_JAR" "$WRAPPER_URL"

ACTUAL_SHA256="$(sha256_of "$TMP_JAR")"
if [ "$ACTUAL_SHA256" != "$WRAPPER_SHA256" ]; then
    echo "ERROR: SHA-256 mismatch for gradle-wrapper.jar: expected $WRAPPER_SHA256, got $ACTUAL_SHA256" >&2
    exit 1
fi

check_target_path
OUT_DIR="$(dirname "$OUT_PATH")"
mkdir -p "$OUT_DIR"
cp "$TMP_JAR" "$TMP_STAGE"
mv "$TMP_STAGE" "$OUT_PATH"

log "Verified and installed Gradle $GRADLE_VERSION wrapper jar at $OUT_PATH"
