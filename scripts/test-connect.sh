#!/usr/bin/env bash
# Sets up a new iPhone and a new iPad in simulators against the test server (BureauUITests/ConnectTests.swift):
# connecting, being approved, syncing, approving another device, being revoked, disconnecting. The app is ad-hoc
# signed, so it has a Keychain and an app group as a real one does. Screenshots go to build/connect/<device>.
# KEEP=1 leaves the server up.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/sims.sh
# Wiped: after key presses from other tests, a simulator can go on hiding its keyboard, which this one waits for.
[[ -n "${PHONE:-}" ]] || PHONE=$(ERASE=1 sims "iPhone 18 Pro")
[[ -n "${PAD:-}" ]] || PAD=$(ERASE=1 sims "iPad Pro 11-inch (M5)")
SIGN=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=)
mkdir -p build
xcodegen generate >/dev/null
[[ -n "${KEEP:-}" ]] || trap 'scripts/testenv.sh down' EXIT
scripts/testenv.sh up > build/testenv.log 2>&1 & server=$!
xcodebuild build-for-testing -project Bureau.xcodeproj -scheme BureauUITests -destination "platform=iOS Simulator,name=$PHONE" \
  -derivedDataPath build/ios-signed "${SIGN[@]}" > build/connect-build.log 2>&1 || { grep " error:" build/connect-build.log | sort -u >&2; wait $server || true; exit 1; }
wait $server || { tail -20 build/testenv.log >&2; exit 1; }
set -a; . .dev/testenv.env; set +a
export TEST_RUNNER_BUREAU_TEST_URL=$BUREAU_TEST_URL TEST_RUNNER_BUREAU_TEST_KEY_CONFIG=$BUREAU_TEST_KEY_CONFIG TEST_RUNNER_BUREAU_TEST_DEVICE_TOKEN=$BUREAU_TEST_DEVICE_TOKEN
run() {
  local name=$1 out=build/connect/$2 ok=0
  rm -rf "$out"; mkdir -p "$out"
  xcrun simctl bootstatus "$name" -b >/dev/null 2>&1 || true
  xcrun simctl uninstall "$name" com.merimerimeri.bureau 2>/dev/null || true
  xcodebuild test-without-building -project Bureau.xcodeproj -scheme BureauUITests -destination "platform=iOS Simulator,name=$name" \
    -derivedDataPath build/ios-signed -resultBundlePath "$out/results.xcresult" -only-testing:BureauUITests/ConnectTests \
    "${SIGN[@]}" > "$out/test.log" 2>&1 || ok=1
  xcrun xcresulttool export attachments --path "$out/results.xcresult" --output-path "$out" >/dev/null 2>&1 || true
  echo "== $name"; grep -E "Test Case .*(passed|failed|skipped)|: error:" "$out/test.log" | cut -c1-260
  return $ok
}
run "$PHONE" phone & a=$!
run "$PAD" pad & b=$!
status=0; wait $a || status=1; wait $b || status=1
exit $status
