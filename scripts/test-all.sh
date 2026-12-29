#!/usr/bin/env bash
# Everything that has to pass before a commit or a release, side by side: the packages on this Mac and on Linux, and the Mac
# and iPhone apps' tests. With --ui, also the agents journey on an iPhone and an iPad and their gestures, which take minutes.
# Each part's output is in build/all/. Not while another test script runs.
set -euo pipefail
cd "$(dirname "$0")/.."
rm -rf build/all; mkdir -p build/all
xcodegen generate >/dev/null
export SKIP_GENERATE=1
names=() pids=()
part() {
  local name=$1; shift
  (start=$SECONDS; "$@" > "build/all/$name.log" 2>&1 && ok=ok || ok=FAILED; echo "$ok $name, $((SECONDS - start)) s"; [[ $ok == ok ]]) &
  names+=("$name") pids+=($!)
}
packages() { for p in Packages/BureauCore Packages/BureauEngine Packages/BureauKit Packages/GhostKit; do (cd $p && swift test -Xswiftc -O) || return 1; done; }
part linux scripts/test-linux.sh
part packages packages
part mac scripts/test-mac.sh
part iphone scripts/test-app.sh
status=0
wait_all() { local i; for i in "${!pids[@]}"; do wait "${pids[$i]}" || { status=1; echo "  see build/all/${names[$i]}.log" >&2; }; done; names=() pids=(); }
wait_all
# After the others: they're timed by what's on screen, and use the same build.
if [[ ${1:-} == --ui ]]; then
  part agents scripts/test-agents.sh; wait_all
  part gestures scripts/test-ui.sh; wait_all
fi
exit $status
