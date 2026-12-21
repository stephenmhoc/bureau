#!/usr/bin/env bash
# M1's end-to-end journeys (Packages/BureauKit/Tests/BureauKitTests/JourneyTests.swift) against the real test
# server: brings it up with scripts/testenv.sh, runs them, and takes it down again.
#   scripts/test-journeys.sh                       all of them
#   scripts/test-journeys.sh Journeys/searchWorksOffline   only what matches this filter
# KEEP=1 leaves the server up afterwards. Its data is kept either way, so the journeys must cope with old records.
set -euo pipefail
cd "$(dirname "$0")/.."

# First, so a compile error doesn't wait for the server.
(cd Packages/BureauKit && swift build --build-tests)
[[ -n "${KEEP:-}" ]] || trap 'scripts/testenv.sh down' EXIT
scripts/testenv.sh up
name="${BUREAU_TEST_NAME:-bureau-testenv}"
set -a; . ".dev/${name#bureau-}.env"; set +a
(cd Packages/BureauKit && swift test --filter "${1:-Journeys}")
