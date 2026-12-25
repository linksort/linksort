#!/bin/bash
# Type-checks every target against the iOS Simulator SDK by invoking the Swift
# compiler from Xcode's toolchain directly. Useful as a fast pre-flight when
# `xcodebuild` is unavailable (e.g. the Xcode license hasn't been accepted for
# the CLI). It does not produce an app bundle — use xcodebuild for that.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
XCODE=${XCODE:-/Applications/Xcode.app}
TC=$XCODE/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin
SDK=$XCODE/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk
TARGET=arm64-apple-ios17.0-simulator
OUT=${OUT:-/tmp/linksort-typecheck}
mkdir -p "$OUT"
COMMON=(-sdk "$SDK" -target "$TARGET" -parse-as-library -swift-version 5 -Xfrontend -warn-concurrency)

echo "== LinksortKit (emit module)"
find "$ROOT/LinksortKit/Sources/LinksortKit" -name '*.swift' -print0 | xargs -0 \
  "$TC/swiftc" "${COMMON[@]}" -module-name LinksortKit -emit-module -emit-module-path "$OUT/LinksortKit.swiftmodule" \
  -emit-library -o "$OUT/libLinksortKit.dylib"

typecheck() {
  local name=$1; shift
  echo "== $name"
  find "$@" -name '*.swift' -print0 | xargs -0 "$TC/swiftc" "${COMMON[@]}" -typecheck -module-name "$name" -I "$OUT"
}

typecheck Linksort "$ROOT/Linksort"
typecheck ShareExtension "$ROOT/ShareExtension"
typecheck SafariExtension "$ROOT/SafariExtension"

XCTEST_FW=$XCODE/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/Library/Frameworks
# StoreKitTest is here since Xcode 27.
SDK_FW=$SDK/Developer/Library/Frameworks
XCTEST_LIB=$XCODE/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/usr/lib
echo "== LinksortTests"
find "$ROOT/LinksortTests" "$ROOT/Linksort" -name '*.swift' -print0 | xargs -0 "$TC/swiftc" "${COMMON[@]}" -typecheck -module-name Linksort -I "$OUT" -F "$XCTEST_FW" -F "$SDK_FW" -I "$XCTEST_LIB" -enable-testing
echo "== LinksortUITests"
find "$ROOT/LinksortUITests" -name '*.swift' -print0 | xargs -0 "$TC/swiftc" "${COMMON[@]}" -typecheck -module-name LinksortUITests -F "$XCTEST_FW" -F "$SDK_FW" -I "$XCTEST_LIB"
echo "OK"
