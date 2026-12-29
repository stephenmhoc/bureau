#!/usr/bin/env bash
# The agents journey on the iPhone and iPad (BureauUITests/AgentJourneyTests.swift): an agent is set up in Settings, given a
# to-do, asks, is answered, finishes and is undone, against a throwaway server on this Mac's loopback. The test plays the agent.
#   scripts/test-agents.sh                          both at once
#   scripts/test-agents.sh "iPhone 18 Pro"          just that simulator, which is made for this and deleted afterwards
# The results and screenshots go to build/agents/.
set -euo pipefail
cd "$(dirname "$0")/.."

out=$PWD/build/agents srv='' sim=''
rm -rf "$out"; mkdir -p "$out"
stop() { [[ -z $srv ]] || { kill "$srv" 2>/dev/null || true; wait "$srv" 2>/dev/null || true; srv=''; }; [[ -z $sim ]] || { xcrun simctl delete "$sim" >/dev/null 2>&1 || true; sim=''; }; }
trap stop EXIT

[[ -n "${SKIP_GENERATE:-}" ]] || xcodegen generate >/dev/null
sign=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=)
xcodebuild build-for-testing -project Bureau.xcodeproj -scheme BureauUITests -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/ios-signed "${sign[@]}" > "$out/build.log" 2>&1 & app=$!
(cd Server && swift build --product BureauServer) || { wait $app || true; exit 1; }
wait $app || { grep -E "error:" "$out/build.log" | sort -u; exit 1; }
server=$(cd Server && swift build --show-bin-path)/BureauServer

failed=0
run() {
  local port=$1 type=$2 d="$out/${2// /-}" n
  trap stop EXIT
  mkdir -p "$d"
  export BUREAU_DB=$d/b.sqlite BUREAU_KEY_FILE=$d/server.key BUREAU_HOST=127.0.0.1 PORT=$port BUREAU_AGENTS_PORT=$((port + 1)) \
    BUREAU_AGENTS_URL=https://localhost:$((port + 2))/mcp BUREAU_WAIT_SECONDS=10
  for n in $PORT $BUREAU_AGENTS_PORT; do ! nc -z 127.0.0.1 "$n" 2>/dev/null || { echo "port $n is taken" >&2; exit 1; }; done
  "$server" keygen "$BUREAU_KEY_FILE" >/dev/null
  TEST_RUNNER_BUREAU_TEST_DEVICE_TOKEN=$("$server" admin new-token testenv)
  "$server" > "$d/server.log" 2>&1 & srv=$!
  for n in $(seq 40); do curl -sf -o /dev/null "http://localhost:$PORT/healthz" && break; sleep 0.25; done
  TEST_RUNNER_BUREAU_TEST_KEY_CONFIG=$(curl -sf "http://localhost:$PORT/key-config" | base64 | tr -d '\n')
  export TEST_RUNNER_BUREAU_TEST_DEVICE_TOKEN TEST_RUNNER_BUREAU_TEST_KEY_CONFIG TEST_RUNNER_BUREAU_TEST_URL=http://localhost:$PORT \
    TEST_RUNNER_BUREAU_TEST_MCP=http://localhost:$BUREAU_AGENTS_PORT/mcp
  sim=$(xcrun simctl create "Bureau agents" "$type")
  xcrun simctl bootstatus "$sim" -b >/dev/null
  xcodebuild test-without-building -project Bureau.xcodeproj -scheme BureauUITests -destination "id=$sim" -derivedDataPath build/ios-signed \
    -resultBundlePath "$d/r.xcresult" -only-testing:BureauUITests/AgentJourneyTests "${sign[@]}" > "$d/test.log" 2>&1 || failed=1
  echo "== $type"
  grep -E "Test Case .*(passed|failed|skipped)|: error:" "$d/test.log" | cut -c1-300 || true
  xcrun xcresulttool export attachments --path "$d/r.xcresult" --output-path "$d/shots" >/dev/null 2>&1 || true
  stop
  rm -f "$d"/b.sqlite* "$d/server.key"
}
(($#)) || set -- "iPhone 18 Pro" "iPad Pro 13-inch (M5)"
port=2391 runs=()
for t in "$@"; do (failed=0; run $port "$t"; exit $failed) & runs+=($!); port=$((port + 3)); done
for r in "${runs[@]}"; do wait "$r" || failed=1; done
exit $failed
