#!/usr/bin/env bash
# iPhone app tests in the simulator, unsigned. SIM picks the simulator (default "iPhone 18 Pro").
# Extra arguments go to xcodebuild, e.g. -only-testing:BureauTests.
set -euo pipefail
cd "$(dirname "$0")/.."
SIM="${SIM:-iPhone 18 Pro}"
mkdir -p build
xcodegen generate >/dev/null
rm -rf build/results.xcresult
xcodebuild test -project Bureau.xcodeproj -scheme Bureau -destination "platform=iOS Simulator,name=$SIM" \
  -derivedDataPath build/ios -resultBundlePath build/results.xcresult \
  CODE_SIGNING_ALLOWED=NO "$@" > build/ios.log 2>&1 || {
    grep -E " error:|✘|Test Case .*failed" build/ios.log | sort -u | cut -c1-200 >&2
    echo "iPhone tests failed; see build/ios.log" >&2
    exit 1
  }
grep -E "✔|TEST SUCCEEDED" build/ios.log | sort -u | cut -c1-120
