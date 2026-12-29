#!/usr/bin/env bash
# Counts the frames an iPhone is late for while the ordinary moves in LagTests are made. SKIP_BUILD=1 uses the last build,
# RECORD=<file.mp4> films it. Optimized, as it ships. A simulator on a quiet Mac shows where the app is slow, not how fast a phone is.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/sims.sh
sim="${SIM:-$(sims "iPhone 18 Pro")}" out="$PWD/build/lag.txt"
flags=(-project Bureau.xcodeproj -scheme BureauUITests -destination "platform=iOS Simulator,name=$sim" -derivedDataPath build/lag
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= SWIFT_OPTIMIZATION_LEVEL=-O GCC_OPTIMIZATION_LEVEL=s)
mkdir -p build; rm -f "$out"
if [[ -z "${SKIP_BUILD:-}" ]]; then
  xcodegen generate >/dev/null
  xcodebuild build-for-testing "${flags[@]}" > build/lag-build.log 2>&1 || { grep "error:" build/lag-build.log | sort -u >&2; exit 1; }
fi
rec=""
if [[ -n "${RECORD:-}" ]]; then
  xcrun simctl bootstatus "$sim" -b >/dev/null 2>&1
  xcrun simctl io "$sim" recordVideo --codec h264 --force "$RECORD" >/dev/null 2>&1 & rec=$!
fi
ok=0; TEST_RUNNER_LAG_FILE="$out" xcodebuild test-without-building "${flags[@]}" "${@:--only-testing:BureauUITests/LagTests}" > build/lag.log 2>&1 || ok=1
[[ -z "$rec" ]] || { kill -INT "$rec"; wait "$rec" 2>/dev/null || true; }
cat "$out"
exit $ok
