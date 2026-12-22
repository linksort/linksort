#!/bin/bash
# Builds Linksort.app for the iOS Simulator *without xcodebuild* (compiles the
# Kit + app with swiftc, compiles the asset catalog with actool, assembles the
# bundle), installs it on a booted simulator and launches it.
#
# This is a development convenience for environments where xcodebuild can't run;
# it does not build the extensions. Usage:
#   scripts/sim-run.sh [--mock|--mock-signed-in] [--device "iPhone 17"] [--screenshot out.png]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
XCODE=${XCODE:-/Applications/Xcode.app}
DEV=$XCODE/Contents/Developer
TC=$DEV/Toolchains/XcodeDefault.xctoolchain/usr/bin
SDK=$DEV/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk
SIMCTL=$DEV/usr/bin/simctl
ACTOOL=$DEV/usr/bin/actool
TARGET=arm64-apple-ios17.0-simulator
OUT=${OUT:-/tmp/linksort-sim}
APP=$OUT/Linksort.app
DEVICE="iPhone 17"
MOCK=""
SHOT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --mock) MOCK="-UITestMock"; shift ;;
    --mock-signed-in) MOCK="-UITestMock -MockSignedIn"; shift ;;
    --device) DEVICE="$2"; shift 2 ;;
    --screenshot) SHOT="$2"; shift 2 ;;
    *) echo "unknown arg $1"; exit 1 ;;
  esac
done

rm -rf "$APP"; mkdir -p "$APP" "$OUT/obj"

echo "== LinksortKit"
find "$ROOT/LinksortKit/Sources/LinksortKit" -name '*.swift' -print0 | xargs -0 \
  "$TC/swiftc" -sdk "$SDK" -target "$TARGET" -parse-as-library -swift-version 5 -Onone -g \
  -module-name LinksortKit -emit-module -emit-module-path "$OUT/obj/LinksortKit.swiftmodule" \
  -emit-library -static -o "$OUT/obj/libLinksortKit.a"

echo "== Linksort"
find "$ROOT/Linksort" -name '*.swift' -print0 | xargs -0 \
  "$TC/swiftc" -sdk "$SDK" -target "$TARGET" -parse-as-library -swift-version 5 -Onone -g \
  -module-name Linksort -I "$OUT/obj" -L "$OUT/obj" -lLinksortKit \
  -Xlinker -rpath -Xlinker @executable_path/Frameworks \
  -emit-executable -o "$APP/Linksort"

echo "== Assets"
if "$ACTOOL" --compile "$APP" --platform iphonesimulator --minimum-deployment-target 17.0 \
  --app-icon AppIcon --output-partial-info-plist "$OUT/obj/assets.plist" \
  --target-device iphone --target-device ipad "$ROOT/Linksort/Assets.xcassets" > "$OUT/obj/actool.log" 2>&1; then
  echo "   compiled asset catalog"
else
  # actool needs a fully initialised Xcode; fall back to loose image files, which
  # UIImage(named:) also resolves. SVG illustrations are rasterised via Quick Look.
  echo "   actool unavailable; copying loose images"
  rm -f "$OUT/obj/assets.plist"
  for dir in "$ROOT"/Linksort/Assets.xcassets/*.imageset; do
    name=$(basename "$dir" .imageset)
    for f in "$dir"/*.png; do [ -f "$f" ] && cp "$f" "$APP/$name.png"; done
    for f in "$dir"/*.svg; do
      [ -f "$f" ] || continue
      tmp=$(mktemp -d)
      qlmanage -t -s 240 -o "$tmp" "$f" >/dev/null 2>&1 || true
      png=$(ls "$tmp"/*.png 2>/dev/null | head -1)
      [ -n "$png" ] && cp "$png" "$APP/$name@3x.png"
      rm -rf "$tmp"
    done
  done
  cp "$ROOT/Linksort/Assets.xcassets/AppIcon.appiconset/AppIcon1024.png" "$APP/AppIcon60x60@2x.png"
  sips -z 120 120 "$APP/AppIcon60x60@2x.png" >/dev/null 2>&1 || true
  cat > "$OUT/obj/assets.plist" <<EOF2
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIcons</key><dict><key>CFBundlePrimaryIcon</key><dict><key>CFBundleIconFiles</key><array><string>AppIcon60x60</string></array></dict></dict>
</dict></plist>
EOF2
fi

echo "== Resources"
cp -R "$ROOT/LinksortKit/Sources/LinksortKit/Resources/Fonts" "$APP/Fonts"

echo "== Info.plist"
cat > "$APP/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleDisplayName</key><string>Linksort</string>
	<key>CFBundleExecutable</key><string>Linksort</string>
	<key>CFBundleIdentifier</key><string>com.linksort.Linksort</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>Linksort</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>CFBundleSupportedPlatforms</key><array><string>iPhoneSimulator</string></array>
	<key>DTPlatformName</key><string>iphonesimulator</string>
	<key>DTSDKName</key><string>iphonesimulator</string>
	<key>MinimumOSVersion</key><string>17.0</string>
	<key>LSRequiresIPhoneOS</key><true/>
	<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
	<key>UILaunchScreen</key><dict/>
	<key>UISupportedInterfaceOrientations</key><array><string>UIInterfaceOrientationPortrait</string><string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string></array>
	<key>UISupportedInterfaceOrientations~ipad</key><array><string>UIInterfaceOrientationPortrait</string><string>UIInterfaceOrientationPortraitUpsideDown</string><string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string></array>
	<key>UIApplicationSupportsIndirectInputEvents</key><true/>
	<key>CFBundleURLTypes</key><array><dict><key>CFBundleTypeRole</key><string>Editor</string><key>CFBundleURLName</key><string>com.linksort.oauth</string><key>CFBundleURLSchemes</key><array><string>linksort</string></array></dict></array>
	<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
	<key>UTExportedTypeDeclarations</key><array><dict><key>UTTypeConformsTo</key><array><string>public.data</string></array><key>UTTypeDescription</key><string>Linksort drag item</string><key>UTTypeIdentifier</key><string>com.linksort.drag-item</string></dict></array>
</dict>
</plist>
EOF
# Merge actool's partial plist (icon names).
if [ -f "$OUT/obj/assets.plist" ]; then
  /usr/libexec/PlistBuddy -c "Merge $OUT/obj/assets.plist" "$APP/Info.plist" >/dev/null 2>&1 || true
fi
# Ad-hoc sign so the simulator accepts the bundle.
codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1 || true

echo "== Simulator ($DEVICE)"
UDID=$("$SIMCTL" list devices available -j 2>/dev/null | python3 -c "import json,sys; d=json.load(sys.stdin); devs=[x for v in d['devices'].values() for x in v if x['name']=='$DEVICE']; print(devs[0]['udid'] if devs else '')")
[ -n "$UDID" ] || { echo "No simulator named $DEVICE"; exit 1; }
"$SIMCTL" boot "$UDID" 2>/dev/null || true
"$SIMCTL" bootstatus "$UDID" -b >/dev/null 2>&1 || true
"$SIMCTL" terminate "$UDID" com.linksort.Linksort >/dev/null 2>&1 || true
"$SIMCTL" install "$UDID" "$APP" 2>&1 | grep -v "license" || true
"$SIMCTL" launch "$UDID" com.linksort.Linksort $MOCK 2>&1 | grep -v "license" || true
if [ -n "$SHOT" ]; then
  sleep "${SHOT_DELAY:-4}"
  "$SIMCTL" io "$UDID" screenshot "$SHOT" 2>&1 | grep -v "license" || true
  echo "screenshot: $SHOT"
fi
