#!/bin/bash
# Build the iPhone app for TestFlight on a Mac, and upload it only when asked.
#
#     tools/testflight_upload.sh            # checks and builds; uploads nothing
#     tools/testflight_upload.sh --upload   # the same, then sends the build to App Store Connect
#
# Uploading is the owner's call: run --upload only on the owner's own go-ahead.
#
# What it does:
#   1. Checks ios/RingDiary/Config/Local.xcconfig (git-ignored) has a team and a bundle id. The team id
#      is never printed (it is masked as X in error lines); the full logs in the work folder keep it and
#      stay on this Mac. TestFlight needs the paid team and the bundle id the phones already use.
#   2. Fetches main from origin and stops unless HEAD is exactly that commit, so only merged code ships.
#   3. Copies that commit with `git archive` into a new folder in the temporary folder (uncommitted changes
#      never ship), with a Local.xcconfig that holds only the checked team and bundle id.
#   4. Archives the Release build. The build number is the UTC time (YYYYMMDDHHMM): it only goes up,
#      which App Store Connect needs. Two runs in the same minute get the same number and App Store
#      Connect refuses the second upload, so wait a minute before a retry. The version is MARKETING_VERSION in the project (one value).
#   5. Exports the archive for App Store Connect. With --upload the export sends it there; without,
#      it leaves the .ipa in the folder and the build is not uploaded to App Store Connect.
# It never installs on a phone, never deletes anything outside its own new folder, and never commits.
set -euo pipefail

UPLOAD=no
if (( $# > 1 )); then
  echo "Too many options ($*). Use no option (build only) or --upload alone. Nothing was built." >&2
  exit 2
fi
case "${1:-}" in
  "") ;;
  --upload) UPLOAD=yes ;;
  *) echo "Unknown option: $1. Use no option (build only) or --upload." >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
LOCAL="$ROOT/ios/RingDiary/Config/Local.xcconfig"

if [ ! -f "$LOCAL" ]; then
  echo "No ios/RingDiary/Config/Local.xcconfig. Make it first (docs/IPHONE.md, Building and installing)." >&2
  exit 1
fi
# The last plain line of each wins, as in an xcconfig file.
# Leading spaces, a trailing // comment and Windows line ends are allowed, as in any xcconfig file.
setting() {
  tr -d '\r' < "$LOCAL" | sed -n "s|^[[:space:]]*$1[[:space:]]*=[[:space:]]*\\([^[:space:]/]*\\)[[:space:]]*\\(//.*\\)\\{0,1\\}\$|\\1|p" | tail -1
}
TEAM="$(setting DEVELOPMENT_TEAM)"
BUNDLE="$(setting RING_BUNDLE_ID)"
if ! [[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "Local.xcconfig has no DEVELOPMENT_TEAM of 10 letters and digits. Nothing was built." >&2
  exit 1
fi
if [ -z "$BUNDLE" ] || [[ "$BUNDLE" == *CHANGE-ME* ]]; then
  echo "Local.xcconfig has no RING_BUNDLE_ID. Nothing was built." >&2
  exit 1
fi

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "xcodebuild is missing: this runs on a Mac with Xcode. Nothing was built." >&2
  exit 1
fi

# Ask GitHub for main now; a cached origin/main could be out of date.
git fetch --quiet origin refs/heads/main
MAIN="$(git rev-parse FETCH_HEAD)"
if [ "$(git rev-parse HEAD)" != "$MAIN" ]; then
  echo "HEAD is not origin's main ($MAIN). Check out main and pull first; only merged code goes to TestFlight." >&2
  exit 1
fi
SHA="$MAIN"   # the full sha, recorded with the build number

BUILD="$(date -u +%Y%m%d%H%M)"
TMP="${TMPDIR:-/tmp}"
WORK="$(mktemp -d "${TMP%/}/app-testflight-$BUILD.XXXXXX")"
git archive "$MAIN" | tar -x -C "$WORK"
# Only the two checked settings go into the build copy, so no other local line (a test flag, say) can
# reach a TestFlight build.
printf 'DEVELOPMENT_TEAM = %s\nRING_BUNDLE_ID = %s\n' "$TEAM" "$BUNDLE" > "$WORK/ios/RingDiary/Config/Local.xcconfig"

VERSION="$(sed -n 's/^[[:space:]]*MARKETING_VERSION = \(.*\);$/\1/p' \
  "$WORK/ios/RingDiary/RingDiary.xcodeproj/project.pbxproj" | sort -u)"
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "The project needs one MARKETING_VERSION of three numbers (found: ${VERSION:-none}). Nothing was built." >&2
  exit 1
fi

echo "Building the app $VERSION ($BUILD) from main $SHA, bundle id $BUNDLE, in $WORK"
cd "$WORK/ios/RingDiary"
# No extra compilation conditions: a TestFlight build never carries a test flag. Xcode also reads a
# settings file named in the environment (XCODE_XCCONFIG_FILE), which could add one, so it is cleared.
unset XCODE_XCCONFIG_FILE
xcodebuild archive -project RingDiary.xcodeproj -scheme RingDiary -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$WORK/App.xcarchive" \
  -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$BUILD" > "$WORK/archive.log" 2>&1 || {
  tail -30 "$WORK/archive.log" | sed "s/$TEAM/X/g" >&2
  echo "The archive failed. Full log: $WORK/archive.log" >&2
  exit 1
}

if [ "$UPLOAD" = yes ]; then DESTINATION=upload; else DESTINATION=export; fi
cat > "$WORK/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>$DESTINATION</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>$TEAM</string>
	<key>uploadSymbols</key>
	<true/>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
</dict>
</plist>
EOF

xcodebuild -exportArchive -archivePath "$WORK/App.xcarchive" \
  -exportOptionsPlist "$WORK/ExportOptions.plist" -exportPath "$WORK/export" \
  -allowProvisioningUpdates > "$WORK/export.log" 2>&1 || {
  tail -30 "$WORK/export.log" | sed "s/$TEAM/X/g" >&2
  echo "The export failed. Full log: $WORK/export.log" >&2
  exit 1
}

if [ "$UPLOAD" = yes ]; then
  echo "UPLOADED: app $VERSION ($BUILD), main $SHA. Apple processes it in 5 to 30 minutes."
else
  echo "BUILT, NOT UPLOADED: app $VERSION ($BUILD), main $SHA, in $WORK/export."
  echo "Run again with --upload to send a build to TestFlight."
fi
