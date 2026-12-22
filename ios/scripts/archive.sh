#!/bin/bash
# Archives a Release build of Linksort (app + extensions) and uploads it to
# App Store Connect using Xcode's automatic signing.
#
# Usage:
#   scripts/archive.sh                 # archive + upload
#   scripts/archive.sh --no-upload     # archive + export an .ipa only (build/export)
#   BUILD_NUMBER=42 scripts/archive.sh # override the build number
#
# Prerequisites: Xcode signed in to the team (Settings → Accounts) with an
# Apple Distribution certificate; or pass an App Store Connect API key via
# -authenticationKeyPath/-authenticationKeyID/-authenticationKeyIssuerID in
# EXTRA_ARGS for unattended use.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
ARCHIVE="$ROOT/build/Linksort.xcarchive"
EXPORT="$ROOT/build/export"
OPTIONS="$ROOT/scripts/ExportOptions.plist"
UPLOAD=1
[ "${1:-}" = "--no-upload" ] && UPLOAD=0
EXTRA_ARGS=${EXTRA_ARGS:-}
VERSION_ARGS=()
[ -n "${BUILD_NUMBER:-}" ] && VERSION_ARGS+=("CURRENT_PROJECT_VERSION=$BUILD_NUMBER")

echo "== Archiving"
xcodebuild -project "$ROOT/Linksort.xcodeproj" -scheme Linksort -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" archive \
  -allowProvisioningUpdates $EXTRA_ARGS "${VERSION_ARGS[@]}" | grep -E "error:|warning: .*Linksort/|ARCHIVE" || true
[ -d "$ARCHIVE" ] || { echo "Archive failed" >&2; exit 1; }

if [ "$UPLOAD" -eq 1 ]; then
  echo "== Uploading to App Store Connect"
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OPTIONS" \
    -exportPath "$EXPORT" -allowProvisioningUpdates $EXTRA_ARGS | grep -E "error:|EXPORT|Upload" || true
  echo "Done. Check App Store Connect → TestFlight for processing status (usually 10–30 min)."
else
  echo "== Exporting .ipa"
  TMP=$(mktemp)
  /usr/libexec/PlistBuddy -x -c "Print" "$OPTIONS" > "$TMP"
  /usr/libexec/PlistBuddy -c "Set :destination export" "$TMP"
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$TMP" \
    -exportPath "$EXPORT" -allowProvisioningUpdates $EXTRA_ARGS | grep -E "error:|EXPORT" || true
  echo "IPA: $EXPORT/Linksort.ipa"
fi
