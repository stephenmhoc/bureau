#!/usr/bin/env bash
# Runs `swift test` for each Swift package on Linux, in Docker on docker-server.
#   scripts/test-linux.sh                         BureauCore, BureauEngine, BureauClient, Server and CLI
#   scripts/test-linux.sh Packages/BureauCore     just the packages named
#   scripts/test-linux.sh -- --filter Merge       extra arguments after -- go to swift test
# Settings: BUREAU_CI_HOST (ssh host, default docker-server),
#           BUREAU_CI_DIR  (remote directory, relative to its home, default bureau-ci)
# On three of the host's four cores: the live server is there too. Not optimized: that saves little here, and building takes
# much longer. The Mac tries all the random histories (`swift test` in BureauEngine); here it's the first three of
# each, and those that once failed. BUREAU_CONVERGENCE_RUNS=40 tries more.
# The remote .build directories are kept between runs, so later runs only rebuild what changed.
set -euo pipefail
cd "$(dirname "$0")/.."

HOST="${BUREAU_CI_HOST:-docker-server}"
DIR="${BUREAU_CI_DIR:-bureau-ci}"
IMAGE=bureau-ci-swift:6.2

pkgs=() extra=()
while (($#)); do
  if [[ $1 == -- ]]; then shift; extra=("$@"); break; fi
  pkgs+=("${1%/}"); shift
done
if ((${#pkgs[@]} == 0)); then
  pkgs=(Packages/BureauCore Packages/BureauEngine Packages/BureauClient)
  [[ -f Server/Package.swift ]] && pkgs+=(Server)
  pkgs+=(CLI)   # and with it BureauKit, as far as it goes on Linux
fi
for p in "${pkgs[@]}"; do
  [[ -f $p/Package.swift ]] || { echo "No Package.swift in $p" >&2; exit 2; }
done

echo "==> syncing to $HOST:$DIR/"
rsync -az --delete --exclude .build --exclude .git --exclude design --exclude DerivedData \
  --exclude build --exclude .dev --exclude .swiftpm --exclude '*.xcodeproj' ./ "$HOST:$DIR/"

# swift:6.2 plus SQLite's headers for GRDB, built once and cached on the host.
echo "==> preparing $IMAGE"
ssh "$HOST" "docker image inspect $IMAGE >/dev/null 2>&1 || docker build -q -t $IMAGE - <<'DOCKERFILE'
FROM swift:6.2
RUN apt-get update && apt-get install -y --no-install-recommends libsqlite3-dev && rm -rf /var/lib/apt/lists/*
DOCKERFILE" >/dev/null

# printf %q keeps any extra arguments intact through ssh's shell.
args=""
((${#extra[@]} == 0)) || args=$(printf '%q ' "${extra[@]}")

failed=() passed=()
for p in "${pkgs[@]}"; do
  echo "==> swift test: $p"
  if ssh "$HOST" "docker run --rm --cpus 3 -e BUREAU_CONVERGENCE_RUNS=${BUREAU_CONVERGENCE_RUNS:-3} -v \"\$HOME/$DIR\":/src -w /src/$p $IMAGE swift test -j 3 $args"; then
    passed+=("$p")
  else
    failed+=("$p")
  fi
done

echo
for p in "${passed[@]+"${passed[@]}"}"; do echo "PASS  $p"; done
for p in "${failed[@]+"${failed[@]}"}"; do echo "FAIL  $p"; done
((${#failed[@]} == 0))
