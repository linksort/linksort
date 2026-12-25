#!/bin/bash
# Generates App Store screenshots for every display class we submit.
#
# It builds the app for the simulator, launches it in "screenshot mode" (a
# DEBUG-only mode that signs in to the real backend with the given account and
# jumps straight to a screen), overrides the status bar (9:41, full battery)
# and saves PNGs sized exactly as App Store Connect expects.
#
# Usage:
#   LINKSORT_EMAIL=you@example.com LINKSORT_PASSWORD=secret scripts/screenshots.sh [options]
#
# Options:
#   --out DIR          Output directory (default: screenshots)
#   --skip-build       Reuse the app built by a previous run
#   --sets a,b,c       Subset of sets to render: iphone-6.3, iphone-6.9, ipad-13
#   --delay SECONDS    Seconds to wait after launch before capturing (default 7)
#   --detail-index N   Which link of the list the detail shot opens (default 0, the first)
#   --base-url URL     Point the app at another backend (e.g. http://localhost:8080)
#
# Output: DIR/<set>/NN-name.png, e.g. screenshots/iphone-6.3/01-links.png
#
# Display classes (App Store Connect, 2025):
#   iphone-6.3  iPhone 17            1206 × 2622   REQUIRED (medium Dynamic Island)
#   iphone-6.9  iPhone 17 Pro Max    1320 × 2868   optional (large Dynamic Island)
#   ipad-13     iPad Pro 13-inch     2064 × 2752   REQUIRED for iPad apps
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
OUT="$ROOT/screenshots"
SKIP_BUILD=0
SETS="iphone-6.3,iphone-6.9,ipad-13"
DELAY=7
DETAIL_INDEX=0
BASE_URL=""
BUNDLE_ID="com.linksort.Linksort"
DERIVED="$ROOT/build/DerivedData"

while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT="$2"; shift 2 ;;
    --skip-build) SKIP_BUILD=1; shift ;;
    --sets) SETS="$2"; shift 2 ;;
    --delay) DELAY="$2"; shift 2 ;;
    --detail-index) DETAIL_INDEX="$2"; shift 2 ;;
    --base-url) BASE_URL="$2"; shift 2 ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 1 ;;
  esac
done

: "${LINKSORT_EMAIL:?Set LINKSORT_EMAIL to the account to sign in with}"
: "${LINKSORT_PASSWORD:?Set LINKSORT_PASSWORD}"

device_for_set() {
  case "$1" in
    iphone-6.3) echo "iPhone 17" ;;
    iphone-6.9) echo "iPhone 17 Pro Max" ;;
    ipad-13) echo "iPad Pro 13-inch (M5)" ;;
    *) echo "unknown set $1" >&2; exit 1 ;;
  esac
}

expected_size_for_set() {
  case "$1" in
    iphone-6.3) echo "1206x2622" ;;
    iphone-6.9) echo "1320x2868" ;;
    ipad-13) echo "2064x2752" ;;
  esac
}

# name|route — rendered in order. The view setting is persisted on the simulator,
# so the first shot pins it back to tiles and the condensed shot comes last.
SHOTS=(
  "01-links|view?setting=tiles"
  "02-link-detail|detail?index=$DETAIL_INDEX"
  "03-chat|chat"
  "04-graph|graph"
  "05-organize|sidebar"
  "06-condensed|view?setting=condensed"
)

APP="$DERIVED/Build/Products/Debug-iphonesimulator/Linksort.app"
if [ "$SKIP_BUILD" -eq 0 ] || [ ! -d "$APP" ]; then
  echo "== Building Linksort.app (Debug, simulator)"
  xcodebuild -project "$ROOT/Linksort.xcodeproj" -scheme Linksort -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DERIVED" \
    build 2>&1 | grep -E "error:|warning: .*Linksort/|BUILD" || true
  [ -d "$APP" ] || { echo "Build failed: $APP not found" >&2; exit 1; }
fi

udid_for() {
  xcrun simctl list devices available -j | python3 -c "
import json,sys
name=sys.argv[1]
d=json.load(sys.stdin)
m=[x for v in d['devices'].values() for x in v if x['name']==name]
print(m[0]['udid'] if m else '')" "$1"
}

IFS=',' read -r -a SET_LIST <<< "$SETS"
for SET in "${SET_LIST[@]}"; do
  DEVICE=$(device_for_set "$SET")
  UDID=$(udid_for "$DEVICE")
  if [ -z "$UDID" ]; then
    echo "!! No simulator named '$DEVICE' — create it in Xcode > Settings > Components/Simulators" >&2
    continue
  fi
  DEST="$OUT/$SET"
  mkdir -p "$DEST"
  echo "== $SET ($DEVICE)"
  xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
  xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || true
  xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
  xcrun simctl status_bar "$UDID" override --time "9:41" --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --operatorName "" --batteryState discharging --batteryLevel 100 >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
  xcrun simctl uninstall "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
  xcrun simctl install "$UDID" "$APP"

  # Skip the iPhone-only drawer shot on iPad (its sidebar is always visible).
  for SHOT in "${SHOTS[@]}"; do
    NAME="${SHOT%%|*}"; ROUTE="${SHOT#*|}"
    if [ "$SET" = "ipad-13" ] && [ "$ROUTE" = "sidebar" ]; then ROUTE="view?setting=tall"; fi
    xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
    # simctl forwards SIMCTL_CHILD_* variables to the launched process.
    if [ -n "$BASE_URL" ]; then export SIMCTL_CHILD_LINKSORT_BASE_URL="$BASE_URL"; fi
    xcrun simctl launch "$UDID" "$BUNDLE_ID" \
      -ScreenshotMode -ScreenshotEmail "$LINKSORT_EMAIL" -ScreenshotPassword "$LINKSORT_PASSWORD" \
      -MockRoute "$ROUTE" >/dev/null
    sleep "$DELAY"
    xcrun simctl io "$UDID" screenshot --type png "$DEST/$NAME.png" >/dev/null 2>&1
    SIZE=$(sips -g pixelWidth -g pixelHeight "$DEST/$NAME.png" | awk '/pixelWidth/{w=$2}/pixelHeight/{h=$2}END{print w"x"h}')
    echo "   $NAME.png  $SIZE"
  done

  xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
  xcrun simctl status_bar "$UDID" clear >/dev/null 2>&1 || true
  xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true

  EXPECTED=$(expected_size_for_set "$SET")
  if [ "$SIZE" != "$EXPECTED" ]; then
    echo "   !! expected $EXPECTED for $SET, got $SIZE — check the simulator device" >&2
  fi
done

echo
echo "Done. Upload each folder to its matching display class in App Store Connect:"
echo "  $OUT/iphone-6.3 → iPhone 6.3\" (required)   $OUT/iphone-6.9 → iPhone 6.9\"   $OUT/ipad-13 → iPad 13\" (required)"
