#!/bin/bash
# Relaunch the mock-mode app on the booted simulator at a given route and take
# a screenshot. Usage: scripts/sim-nav.sh <route-with-query> <out.png> [device]
#   e.g. scripts/sim-nav.sh "detail?id=l1" /tmp/d.png
set -euo pipefail
SIMCTL=/Applications/Xcode.app/Contents/Developer/usr/bin/simctl
DEVICE=${3:-booted}
$SIMCTL terminate "$DEVICE" com.linksort.Linksort >/dev/null 2>&1 || true
$SIMCTL launch "$DEVICE" com.linksort.Linksort -UITestMock -MockSignedIn -MockRoute "$1" 2>&1 | grep -v license || true
sleep "${SHOT_DELAY:-3.5}"
$SIMCTL io "$DEVICE" screenshot "$2" 2>&1 | grep -v license || true
