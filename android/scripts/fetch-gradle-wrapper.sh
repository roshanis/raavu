#!/usr/bin/env bash
# Downloads the official Gradle 9.9.4 wrapper jar into the gitignored gradle/wrapper/ folder,
# verifies its pinned SHA-256 checksum, and fails loudly on any mismatch.
#
# Keeping gradle-wrapper.jar out of git preserves tests/test_repo_privacy.py's promise P3 rule
# (no unreviewed tracked binaries).
#
# Environment overrides (RAAVU_GRADLE_WRAPPER_URL, RAAVU_GRADLE_WRAPPER_SHA256) are ONLY accepted
# together with RAAVU_GRADLE_WRAPPER_OUT_PATH pointing to a non-default location, so a real build
# cannot be given a different jar or checksum.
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
DEFAULT_URL="https://raw.githubusercontent.com/gradle/gradle/v9.9.4/gradle/wrapper/gradle-wrapper.jar"
DEFAULT_SHA256="621008afc4f5d59357fcf06ffa644dd5aade5e091bdc363742710445f73cdaf8"
DEFAULT_OUT_PATH="$ANDROID_DIR/gradle/wrapper/gradle-wrapper.jar"

canonical_path() {
    local target="$1"
    local dir base
    dir="$(dirname "$target")"
    base="$(basename "$target")"
    if [ -d "$dir" ]; then
        printf '%s/%s\n' "$(cd "$dir" && pwd -P)" "$base"
    else
        printf '%s\n' "$target"
    fi
}

HAS_OVERRIDE=0
if [ -n "${RAAVU_GRADLE_WRAPPER_URL+x}" ] || [ -n "${RAAVU_GRADLE_WRAPPER_SHA256+x}" ]; then
    HAS_OVERRIDE=1
fi

if [ "$HAS_OVERRIDE" -eq 1 ]; then
    if [ -z "${RAAVU_GRADLE_WRAPPER_OUT_PATH:-}" ]; then
        echo "ERROR: RAAVU_GRADLE_WRAPPER_URL/SHA256 overrides require RAAVU_GRADLE_WRAPPER_OUT_PATH." >&2
        exit 1
    fi
    if [ "$(canonical_path "$RAAVU_GRADLE_WRAPPER_OUT_PATH")" = "$(canonical_path "$DEFAULT_OUT_PATH")" ]; then
        echo "ERROR: RAAVU_GRADLE_WRAPPER_URL/SHA256 overrides cannot target the default wrapper path." >&2
        exit 1
    fi
    WRAPPER_URL="${RAAVU_GRADLE_WRAPPER_URL:-$DEFAULT_URL}"
    WRAPPER_SHA256="${RAAVU_GRADLE_WRAPPER_SHA256:-$DEFAULT_SHA256}"
    OUT_PATH="$RAAVU_GRADLE_WRAPPER_OUT_PATH"
else
    WRAPPER_URL="$DEFAULT_URL"
    WRAPPER_SHA256="$DEFAULT_SHA256"
    OUT_PATH="${RAAVU_GRADLE_WRAPPER_OUT_PATH:-$DEFAULT_OUT_PATH}"
fi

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

# Fast path: skip download if already present and verified.
if [ -f "$OUT_PATH" ]; then
    if [ "$(sha256_of "$OUT_PATH")" = "$WRAPPER_SHA256" ]; then
        log "Gradle $GRADLE_VERSION wrapper jar already verified at $OUT_PATH"
        exit 0
    fi
    echo "Existing gradle-wrapper.jar at $OUT_PATH did not match pinned SHA-256; re-fetching..." >&2
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/raavu-gradle-wrapper.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT HUP INT TERM

TMP_JAR="$TMP_DIR/gradle-wrapper.jar"
log "Downloading Gradle $GRADLE_VERSION wrapper jar from $WRAPPER_URL..."
curl -fsSL -o "$TMP_JAR" "$WRAPPER_URL"

ACTUAL_SHA256="$(sha256_of "$TMP_JAR")"
if [ "$ACTUAL_SHA256" != "$WRAPPER_SHA256" ]; then
    echo "ERROR: SHA-256 mismatch for gradle-wrapper.jar: expected $WRAPPER_SHA256, got $ACTUAL_SHA256" >&2
    exit 1
fi

OUT_DIR="$(dirname "$OUT_PATH")"
mkdir -p "$OUT_DIR"
cp "$TMP_JAR" "$OUT_PATH.tmp.$$"
mv "$OUT_PATH.tmp.$$" "$OUT_PATH"

log "Verified and installed Gradle $GRADLE_VERSION wrapper jar at $OUT_PATH"
