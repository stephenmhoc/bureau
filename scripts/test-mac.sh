#!/usr/bin/env bash
# Mac app tests, ad-hoc signed on the .dev identity, so no Apple account is needed and the Bureau
# in /Applications is never touched. Extra arguments go to xcodebuild, e.g. -only-testing:BureauMacTests.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
xcodegen generate >/dev/null
rm -rf build/results-mac.xcresult
xcodebuild test -project Bureau.xcodeproj -scheme BureauMac -configuration Debug -destination platform=macOS \
  -derivedDataPath build/mac -resultBundlePath build/results-mac.xcresult \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= \
  CODE_SIGN_ENTITLEMENTS="$PWD/scripts/macdev.entitlements" "$@" > build/mac.log 2>&1 || {
    grep -E " error:|✘|Test Case .*failed" build/mac.log | sort -u | cut -c1-200 >&2
    echo "Mac tests failed; see build/mac.log" >&2
    exit 1
  }
grep -E "✔|TEST SUCCEEDED" build/mac.log | sort -u | cut -c1-120
