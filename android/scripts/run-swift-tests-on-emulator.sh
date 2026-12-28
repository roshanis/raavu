#!/usr/bin/env bash
# Cross-compiles the Swift package test suites (ios/RingDiaryCore, ios/RingKit, android/engine)
# for Android arm64 (aarch64-unknown-linux-android31) using Swift 6.4.4 + swift-6.4.4-RELEASE_android,
# stages their golden/fixture files and Swift runtime libraries on a running Android emulator via adb,
# runs every test binary without skipping any test, and prints exact passed / failed / skipped counts.
#
# Never touches real rings, real phones, or Bluetooth, never accepts SDK licenses, and never modifies Xcode's Swift.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
SWIFT_VERSION="${SWIFT_VERSION:-6.4.4}"
SWIFT_SDK_ID="${SWIFT_SDK_ID:-swift-6.4.4-RELEASE_android}"
ANDROID_TRIPLE="${ANDROID_TRIPLE:-aarch64-unknown-linux-android31}"

case "$ANDROID_TRIPLE" in
    aarch64-*)
        NDK_LIB_TRIPLE="aarch64-linux-android"
        SWIFT_ARCH="aarch64"
        ;;
    x86_64-*)
        NDK_LIB_TRIPLE="x86_64-linux-android"
        SWIFT_ARCH="x86_64"
        ;;
    *)
        echo "ERROR: unsupported ANDROID_TRIPLE: $ANDROID_TRIPLE" >&2
        exit 1
        ;;
esac

ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
ADB="${ADB:-$ANDROID_HOME/platform-tools/adb}"
SWIFTLY="${SWIFTLY_BIN:-$(command -v swiftly || true)}"

if [ ! -x "$ADB" ]; then
    echo "ERROR: adb not found at $ADB (set ANDROID_HOME or ADB)." >&2
    exit 1
fi

# Strictly validate the target emulator BEFORE issuing any device-targeted adb command:
# 1) Serial must match emulator-<number>
# 2) Serial must appear as an online "device" in `adb devices`
# 3) The target device itself must report emulator properties (`ro.kernel.qemu=1` or `ro.boot.qemu=1`).
CONNECTED_EMULATORS="$("$ADB" devices | awk '$2 == "device" && $1 ~ /^emulator-[0-9]+$/ {print $1}')"

if [ -n "${ANDROID_SERIAL:-}" ]; then
    case "$ANDROID_SERIAL" in
        emulator-[0-9]*)
            if ! printf '%s\n' "$ANDROID_SERIAL" | grep -Eq '^emulator-[0-9]+$'; then
                echo "ERROR: refusing ANDROID_SERIAL='$ANDROID_SERIAL': must match emulator-<number>." >&2
                exit 1
            fi
            ;;
        *)
            echo "ERROR: refusing ANDROID_SERIAL='$ANDROID_SERIAL': must match emulator-<number>." >&2
            exit 1
            ;;
    esac
    if ! printf '%s\n' "$CONNECTED_EMULATORS" | grep -Fxq "$ANDROID_SERIAL"; then
        echo "ERROR: refusing ANDROID_SERIAL='$ANDROID_SERIAL': not in connected emulator list." >&2
        exit 1
    fi
    SERIAL="$ANDROID_SERIAL"
else
    SERIAL="$(printf '%s\n' "$CONNECTED_EMULATORS" | head -n 1)"
fi

if [ -z "$SERIAL" ]; then
    echo "ERROR: no booted Android emulator found via adb devices." >&2
    exit 1
fi

adb_cmd() {
    "$ADB" -s "$SERIAL" "$@"
}

IS_QEMU="$(adb_cmd shell getprop ro.kernel.qemu 2>/dev/null | tr -d '\r\n' || true)"
IS_BOOT_QEMU="$(adb_cmd shell getprop ro.boot.qemu 2>/dev/null | tr -d '\r\n' || true)"
if [ "$IS_QEMU" != "1" ] && [ "$IS_BOOT_QEMU" != "1" ]; then
    echo "ERROR: refusing to run against $SERIAL: device did not confirm it is an emulator (ro.kernel.qemu='$IS_QEMU', ro.boot.qemu='$IS_BOOT_QEMU')." >&2
    exit 1
fi

if [ -z "$SWIFTLY" ] || [ ! -x "$SWIFTLY" ]; then
    echo "ERROR: swiftly not found (set SWIFTLY_BIN or install swiftly)." >&2
    exit 1
fi

SDK_BUNDLE=""
for candidate in \
    "$HOME/Library/org.swift.swiftpm/swift-sdks/${SWIFT_SDK_ID}.artifactbundle/swift-android" \
    "$HOME/.swiftpm/swift-sdks/${SWIFT_SDK_ID}.artifactbundle/swift-android"; do
    if [ -d "$candidate" ]; then
        SDK_BUNDLE="$candidate"
        break
    fi
done
if [ -z "$SDK_BUNDLE" ]; then
    echo "ERROR: Swift SDK bundle $SWIFT_SDK_ID not found." >&2
    exit 1
fi

LIBCPP="$SDK_BUNDLE/ndk-sysroot/usr/lib/$NDK_LIB_TRIPLE/libc++_shared.so"
if [ ! -f "$LIBCPP" ]; then
    echo "ERROR: libc++_shared.so not found at $LIBCPP; run setup-android-sdk.sh first." >&2
    exit 1
fi

SWIFT_RUNTIME_DIR="$SDK_BUNDLE/swift-resources/usr/lib/swift-$SWIFT_ARCH/android"
if [ ! -d "$SWIFT_RUNTIME_DIR" ]; then
    echo "ERROR: Swift Android runtime directory not found at $SWIFT_RUNTIME_DIR." >&2
    exit 1
fi

echo "Using emulator: $SERIAL"
echo "Emulator page size: $(adb_cmd shell getconf PAGESIZE | tr -d '\r')"
echo "Emulator ABI:       $(adb_cmd shell getprop ro.product.cpu.abi | tr -d '\r')"
echo "Emulator SDK:       $(adb_cmd shell getprop ro.build.version.sdk | tr -d '\r')"

echo "=== Fetching and verifying official SQLite amalgamation for Android ==="
bash "$REPO_ROOT/android/scripts/fetch-sqlite.sh"

# Create a fresh per-run directory on the emulator, immediately removing it via rmdir if mktemp
# returns an unexpected path, and delete ONLY that directory on exit.
RAW_REMOTE_ROOT="$(adb_cmd shell 'LC_ALL=C; d="$(mktemp -d /data/local/tmp/raavu-tests.XXXXXX)" || exit 1
case "$d" in
    /data/local/tmp/raavu-tests.*)
        suffix="${d#/data/local/tmp/raavu-tests.}"
        case "$suffix" in
            ""|*[!A-Za-z0-9_-]*)
                rmdir "$d" 2>/dev/null || true
                exit 1
                ;;
        esac
        ;;
    *)
        rmdir "$d" 2>/dev/null || true
        exit 1
        ;;
esac
printf "%s\n" "$d"')" || {
    echo "ERROR: unexpected remote staging directory from mktemp." >&2
    exit 1
}
REMOTE_ROOT="$(printf '%s' "$RAW_REMOTE_ROOT" | tr -d '\r\n')"
if ! printf '%s\n' "$REMOTE_ROOT" | grep -Eq '^/data/local/tmp/raavu-tests\.[A-Za-z0-9_-]+$'; then
    while IFS= read -r line; do
        line="$(printf '%s' "$line" | tr -d '\r')"
        if printf '%s\n' "$line" | grep -Eq '^/data/local/tmp/raavu-tests\.[A-Za-z0-9_-]+$'; then
            adb_cmd shell "rmdir '$line'" >/dev/null 2>&1 || true
        fi
    done <<< "$RAW_REMOTE_ROOT"
    echo "ERROR: unexpected remote staging directory '$REMOTE_ROOT'." >&2
    exit 1
fi

CLEANED_UP=0
cleanup_remote() {
    if [ "$CLEANED_UP" -eq 0 ] && [ -n "${REMOTE_ROOT:-}" ]; then
        CLEANED_UP=1
        adb_cmd shell "rm -rf '$REMOTE_ROOT'" >/dev/null 2>&1 || true
    fi
}
on_signal() {
    local exit_code="$1"
    trap - HUP INT TERM
    cleanup_remote
    exit "$exit_code"
}
trap cleanup_remote EXIT
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

echo "=== Staging runtime libraries and test fixtures on emulator ($REMOTE_ROOT) ==="
adb_cmd shell "mkdir -p '$REMOTE_ROOT/bin' '$REMOTE_ROOT/tmp'"
adb_cmd push "$LIBCPP" "$REMOTE_ROOT/bin/libc++_shared.so" >/dev/null
for so in "$SWIFT_RUNTIME_DIR"/*.so; do
    if [ -f "$so" ]; then
        adb_cmd push "$so" "$REMOTE_ROOT/bin/$(basename "$so")" >/dev/null
    fi
done

stage_dir() {
    local rel="$1"
    local parent
    parent="$(dirname "$rel")"
    adb_cmd shell "mkdir -p '$REMOTE_ROOT/$parent'"
    adb_cmd push "$REPO_ROOT/$rel" "$REMOTE_ROOT/$parent/" >/dev/null
}

stage_dir "ios/RingKit/Sources/RingScores"
stage_dir "ios/RingKit/Tests/Golden"
stage_dir "ios/RingKit/Tests/RingGuardTests/Golden"
stage_dir "ios/RingKit/Tests/RingDecodeTests/Golden"
stage_dir "ios/RingKit/Tests/RingScoresTests/Golden"
stage_dir "ios/RingKit/Tests/RingKitTests/Golden"
stage_dir "ios/RingDiaryCore/Tests/RingDiaryCoreTests/Fixtures"

OVERALL_FAILED=0

run_package_tests() {
    local pkg_rel="$1"
    local pkg_dir="$REPO_ROOT/$pkg_rel"
    local pkg_slug
    pkg_slug="$(echo "$pkg_rel" | tr '/' '_')"
    # Keep cross-compiled SwiftBuild scratch trees under android/ (never under ios/, where
    # tests/test_release_safety.py scans every Swift file outside .build/).
    local scratch="$REPO_ROOT/android/.build-swift-tests/$pkg_slug"
    echo ""
    echo "=== Building tests for $pkg_rel ($ANDROID_TRIPLE) ==="
    "$SWIFTLY" run "+$SWIFT_VERSION" swift build \
        --package-path "$pkg_dir" \
        --scratch-path "$scratch" \
        --build-tests \
        --swift-sdk "$SWIFT_SDK_ID" \
        --triple "$ANDROID_TRIPLE"

    local bin_dir
    bin_dir="$("$SWIFTLY" run "+$SWIFT_VERSION" swift build \
        --package-path "$pkg_dir" \
        --scratch-path "$scratch" \
        --build-tests \
        --swift-sdk "$SWIFT_SDK_ID" \
        --triple "$ANDROID_TRIPLE" \
        --show-bin-path | tail -n 1)"

    local pkg_bin_dir="$REMOTE_ROOT/pkg-$pkg_slug"
    adb_cmd shell "mkdir -p '$pkg_bin_dir'"

    # Push package-built shared libraries (e.g. *Tests.so, libRaavuEngineJNI.so).
    for so in "$bin_dir"/*.so; do
        if [ -f "$so" ]; then
            adb_cmd push "$so" "$pkg_bin_dir/$(basename "$so")" >/dev/null
        fi
    done

    # Swift 6.4 SwiftBuild emits one *-test-runner per test target; older toolchains emit *PackageTests.xctest.
    local runners=()
    while IFS= read -r line; do
        [ -n "$line" ] && runners+=("$line")
    done < <(find "$bin_dir" -maxdepth 1 -type f \( -name '*-test-runner' -o -name '*PackageTests.xctest' \) | sort)

    if [ "${#runners[@]}" -eq 0 ]; then
        echo "ERROR: no test runners found in $bin_dir" >&2
        exit 1
    fi

    echo "Found ${#runners[@]} test runner(s) for $pkg_rel"
    for runner in "${runners[@]}"; do
        local name
        name="$(basename "$runner")"
        local remote_bin="$pkg_bin_dir/$name"
        adb_cmd push "$runner" "$remote_bin" >/dev/null
        adb_cmd shell "chmod +x '$remote_bin'"
        echo "--- Running $name ---"
        if ! adb_cmd shell "LD_LIBRARY_PATH='$pkg_bin_dir:$REMOTE_ROOT/bin' TMPDIR='$REMOTE_ROOT/tmp' RAAVU_TEST_ROOT='$REMOTE_ROOT' '$remote_bin'"; then
            echo "FAILED: $pkg_rel :: $name" >&2
            OVERALL_FAILED=1
        fi
    done
}

run_package_tests "ios/RingDiaryCore"
run_package_tests "ios/RingKit"
run_package_tests "android/engine"

if [ "$OVERALL_FAILED" -ne 0 ]; then
    echo ""
    echo "=== ONE OR MORE ANDROID SWIFT TEST SUITES FAILED ===" >&2
    exit 1
fi

echo ""
echo "=== All Android Swift test suites passed ==="
