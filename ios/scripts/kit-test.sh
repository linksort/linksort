#!/bin/bash
# Builds and runs the LinksortKit unit tests on macOS without needing `xcodebuild`
# (works even when the Xcode license hasn't been accepted for the CLI).
set -euo pipefail
cd "$(dirname "$0")/../LinksortKit"
XCODE=${XCODE:-/Applications/Xcode.app}
XSWIFT=$XCODE/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift
PLAT=$XCODE/Contents/Developer/Platforms/MacOSX.platform/Developer
FW=$PLAT/Library/Frameworks
SDKROOT=$PLAT/SDKs/MacOSX.sdk "$XSWIFT" build --build-tests --sdk "$PLAT/SDKs/MacOSX.sdk" \
  -Xswiftc -plugin-path -Xswiftc "$PLAT/usr/lib/swift/host/plugins" \
  -Xswiftc -F -Xswiftc "$FW" -Xswiftc -I -Xswiftc "$PLAT/usr/lib" \
  -Xlinker -F -Xlinker "$FW" -Xlinker -L -Xlinker "$PLAT/usr/lib" \
  -Xlinker -rpath -Xlinker "$FW" -Xlinker -rpath -Xlinker "$PLAT/usr/lib" 2>&1 | grep -v "ld: warning" || true
DYLD_FRAMEWORK_PATH="$FW" DYLD_LIBRARY_PATH="$PLAT/usr/lib" \
  "$PLAT/Library/Xcode/Agents/xctest" .build/debug/LinksortKitTests.xctest 2>&1 \
  | grep -E "Test Suite|Test Case.*(failed|error)|Executed|error:|XCTAssert"
