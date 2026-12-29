#!/usr/bin/env bash
# Mac app tests, ad-hoc signed on the .dev identity, so no Apple account is needed and the Bureau
# in /Applications is never touched. The suites with real windows wait for them to lay out, so they're shared out over
# several copies of the app at once; every suite not named below is in the last one, so a new one is never left out.
# Arguments go to xcodebuild and run in one copy, e.g. -only-testing:BureauMacTests/NoteTableTests.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
flags=(-project Bureau.xcodeproj -scheme BureauMac -configuration Debug -destination platform=macOS -derivedDataPath build/mac
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=
  CODE_SIGN_ENTITLEMENTS="$PWD/scripts/macdev.entitlements")
[[ -n "${SKIP_GENERATE:-}" ]] || xcodegen generate >/dev/null
xcodebuild build-for-testing "${flags[@]}" > build/mac.log 2>&1 || { grep -E " error:" build/mac.log | sort -u | cut -c1-200 >&2; echo "The Mac app didn't build; see build/mac.log" >&2; exit 1; }

rm -rf build/results-mac*.xcresult build/mac-[0-9].log
run() {
  local n=$1 log=build/mac-$1.log; shift
  xcodebuild test-without-building "${flags[@]}" -resultBundlePath "build/results-mac-$n.xcresult" "$@" > "$log" 2>&1 || {
    grep -E " error:|✘|Test Case .*failed" "$log" | sort -u | cut -c1-200 >&2
    echo "Mac tests failed; see $log" >&2
    return 1
  }
  # A name that matches nothing passes too.
  grep -qE "✔ Test run with [1-9]" "$log" || { echo "No Mac tests ran; see $log" >&2; return 1; }
  grep -hE "✔ Test run" "$log" | cut -c1-120
}
if (($#)); then run 0 "$@"; exit; fi

# The longest test of all has a copy to itself.
any="NoteTableTests/anythingAtAllKeepsThePageTheNoteAndTheCellTheSame(_:)"
copies=("$any" "NoteTableTests" "NoteTypingTests QuickNoteTests" "HandwrittenPageTests ListSwitchingTests PublishSheetTests" "NoteEditorTests NoteLinkTests" "NoteImagesTests NoteFindingTests TableTunerTests")
pids=() rest=() n=0
for suites in "${copies[@]}"; do
  only=()
  for s in $suites; do only+=("-only-testing:BureauMacTests/$s") rest+=("-skip-testing:BureauMacTests/$s"); done
  [[ $suites != NoteTableTests ]] || only+=("-skip-testing:BureauMacTests/$any")
  n=$((n + 1)); run $n "${only[@]}" & pids+=($!)
done
run $((n + 1)) "${rest[@]}" & pids+=($!)
status=0; for p in "${pids[@]}"; do wait "$p" || status=1; done
exit $status
