#!/usr/bin/env bash
# An agent's question, from the server to a notification on an iPhone or iPad and back (BureauUITests/NoticeTests.swift), with
# Bureau closed. The server runs on this Mac, and `simctl push` stands in for Apple. It makes a simulator of its own, a TYPE
# (default "iPhone 18 Pro"), and deletes it afterwards
# unless KEEP=1. Screenshots go to build/notices/<TYPE>.
set -euo pipefail
cd "$(dirname "$0")/.."
TYPE="${TYPE:-iPhone 18 Pro}" PORT="${PORT:-2399}"
SIGN=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=)
out="$PWD/build/notices/$TYPE"
rm -rf "$out"; mkdir -p "$out/push"
xcodegen generate >/dev/null
(cd Server && swift build --product BureauServer > "$out/server-build.log" 2>&1) || { grep error: "$out/server-build.log" >&2; exit 1; }
data=$(mktemp -d); server=Server/.build/debug/BureauServer
trap '{ kill -9 $(jobs -p) && wait; } 2>/dev/null || true; rm -rf "$data"; [[ -n "${KEEP:-}" ]] || xcrun simctl delete "$UDID" 2>/dev/null || true' EXIT
UDID=$(xcrun simctl create "Bureau notices" "$TYPE" 2>/dev/null)
$server keygen "$data/key" >/dev/null
export BUREAU_KEY_FILE="$data/key" BUREAU_DB="$data/bureau.sqlite" BUREAU_HOST=127.0.0.1
token=$($server admin new-token testenv)
PORT=$PORT $server > "$out/server.log" 2>&1 &
for _ in $(seq 40); do curl -sf -o /dev/null "http://localhost:$PORT/healthz" && break; sleep 0.25; done
xcodebuild build-for-testing -project Bureau.xcodeproj -scheme BureauUITests -destination "platform=iOS Simulator,id=$UDID" \
  -derivedDataPath build/ios-signed "${SIGN[@]}" > "$out/build.log" 2>&1 || { grep " error:" "$out/build.log" | sort -u >&2; exit 1; }
xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || true
(while sleep 0.2; do for f in "$out"/push/*.json; do
  [[ -f $f ]] || continue
  xcrun simctl push "$UDID" com.merimerimeri.bureau "$f" >> "$out/push.log" 2>&1 || true
  rm -f "$f"
done; done) &
export TEST_RUNNER_BUREAU_TEST_URL=http://localhost:$PORT TEST_RUNNER_BUREAU_TEST_DEVICE_TOKEN=$token TEST_RUNNER_BUREAU_TEST_PUSHES="$out/push"
TEST_RUNNER_BUREAU_TEST_KEY_CONFIG=$(curl -sf "http://localhost:$PORT/key-config" | base64 | tr -d '\n'); export TEST_RUNNER_BUREAU_TEST_KEY_CONFIG
status=0
xcodebuild test-without-building -project Bureau.xcodeproj -scheme BureauUITests -destination "platform=iOS Simulator,id=$UDID" \
  -derivedDataPath build/ios-signed -resultBundlePath "$out/results.xcresult" -only-testing:BureauUITests/NoticeTests "${SIGN[@]}" > "$out/test.log" 2>&1 || status=1
xcrun xcresulttool export attachments --path "$out/results.xcresult" --output-path "$out" >/dev/null 2>&1 || true
grep -E "Test Case .*(passed|failed|skipped)|: error:|took .* to reach" "$out/test.log" | sort -u | cut -c1-300
exit $status
