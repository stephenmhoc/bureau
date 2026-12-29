#!/usr/bin/env bash
# The iPhone and iPad gesture journeys, on both at once. Extra arguments go to xcodebuild, e.g.
# -only-testing:BureauUITests/GestureTests/testDraggingARowReordersIt. RECORD=<folder> keeps a video of each.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/sims.sh
[[ -n "${PHONE:-}" ]] || PHONE=$(sims "iPhone 18 Pro")
[[ -n "${PAD:-}" ]] || PAD=$(sims "iPad Pro 11-inch (M5)")
sign=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=)
mkdir -p build
[ -n "${SKIP_GENERATE:-}" ] || xcodegen generate >/dev/null
xcodebuild build-for-testing -project Bureau.xcodeproj -scheme BureauUITests -destination "platform=iOS Simulator,name=$PHONE" \
  -derivedDataPath build/ios-signed "${sign[@]}" > build/ui-build.log 2>&1 || { grep " error:" build/ui-build.log | sort -u >&2; exit 1; }
run() {
  local name=$1 log=$2 rec=""
  if [ -n "${RECORD:-}" ]; then
    mkdir -p "$RECORD"; xcrun simctl bootstatus "$name" -b >/dev/null 2>&1
    xcrun simctl io "$name" recordVideo --codec h264 --force "$RECORD/$log.mp4" >/dev/null 2>&1 & rec=$!
  fi
  local ok=0
  xcodebuild test-without-building -project Bureau.xcodeproj -scheme BureauUITests -destination "platform=iOS Simulator,name=$name" \
    -derivedDataPath build/ios-signed "${sign[@]}" -skip-testing:BureauUITests/LagTests "${@:3}" > "build/$log.log" 2>&1 || ok=1
  [ -z "$rec" ] || { kill -INT "$rec"; wait "$rec" 2>/dev/null || true; }
  echo "== $name"; grep -E "Test Case .*(passed|failed|skipped)|: error:" "build/$log.log" | sed -E 's/^.*(Bureau\/|GestureTests )//' | cut -c1-220
  return $ok
}
run "$PHONE" ui-phone "$@" & a=$!
run "$PAD" ui-pad "$@" & b=$!
status=0; wait $a || status=1; wait $b || status=1
exit $status
