#!/usr/bin/env bash
# iPhone app tests, shared out over three simulators at once; every suite not named below is in the last one, so a new one is
# never left out. Ad-hoc signed, with the same build as the other iPhone and iPad scripts.
# Arguments go to xcodebuild and run in the first (SIM, or one of its own; see sims.sh), e.g. -only-testing:BureauTests/EditingTests.
# Simulators it started are shut down again; KEEP=1 leaves them, which makes the next run faster.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/sims.sh
mkdir -p build
flags=(-project Bureau.xcodeproj -scheme Bureau -derivedDataPath build/ios-signed CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=)
[[ -n "${SKIP_GENERATE:-}" ]] || xcodegen generate >/dev/null
types=("iPhone 18 Pro" "iPhone Air" "iPhone 17")
(($#)) && types=("iPhone 18 Pro")
sims=() before=$(xcrun simctl list devices booted) names=$(mktemp)
[[ -z "${SIM:-}" ]] || { sims=("$SIM"); types=("${types[@]:1}"); }
# They boot while it builds.
{ ((${#types[@]} == 0)) || sims "${types[@]}"; } > "$names" & booting=$!
finish() {
  # Still going only if the build failed: give up on them.
  pkill -P $booting 2>/dev/null || true; wait $booting 2>/dev/null || true
  [[ -n "${KEEP:-}" ]] || while IFS= read -r s; do
    grep -qF "    $s (" <<< "$before" || xcrun simctl shutdown "$s" 2>/dev/null || true
  done < <([[ -z "${SIM:-}" ]] || echo "$SIM"; cat "$names")
  rm -f "$names"
}
trap finish EXIT
xcodebuild build-for-testing "${flags[@]}" -destination 'generic/platform=iOS Simulator' > build/ios.log 2>&1 || { grep -E " error:" build/ios.log | sort -u | cut -c1-200 >&2; echo "The iPhone app didn't build; see build/ios.log" >&2; exit 1; }
wait $booting || { echo "No simulators to test on" >&2; exit 1; }
while IFS= read -r s; do sims+=("$s"); done < "$names"
for s in "${sims[@]}"; do xcrun simctl bootstatus "$s" -b >/dev/null 2>&1 & done
wait

rm -rf build/results-[0-9].xcresult build/ios-[0-9].log
run() {
  local n=$1 log=build/ios-$1.log sim=${sims[$1]}; shift
  xcodebuild test-without-building "${flags[@]}" -destination "platform=iOS Simulator,name=$sim" -resultBundlePath "build/results-$n.xcresult" "$@" > "$log" 2>&1 || {
    grep -E " error:|✘|Test Case .*failed" "$log" | sort -u | cut -c1-200 >&2
    echo "iPhone tests failed; see $log" >&2
    return 1
  }
  # A name that matches nothing passes too.
  grep -qE "✔ Test run with [1-9]" "$log" || { echo "No iPhone tests ran; see $log" >&2; return 1; }
  grep -hE "✔ Test run" "$log" | cut -c1-120
}
if (($#)); then run 0 "$@"; exit; fi

T=BureauTests
run 0 -only-testing:$T/NoteTableTests & a=$!
run 1 -only-testing:$T/NoteEditorTests -only-testing:$T/NoteImageTests & b=$!
run 2 -skip-testing:$T/NoteTableTests -skip-testing:$T/NoteEditorTests -skip-testing:$T/NoteImageTests & c=$!
status=0; for p in $a $b $c; do wait $p || status=1; done
exit $status
