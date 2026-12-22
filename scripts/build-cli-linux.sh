#!/usr/bin/env bash
# Builds the Linux `bureau` for cloud agents, x86_64 and arm64, in Docker on docker-server, and checks each one runs in
# an empty container. Copies them to CLI/.build/linux with their SHA-256 sums. Publishes nothing: see
# docs/RELEASING.md, "The Linux CLI".
#   scripts/build-cli-linux.sh           build and check
#   scripts/build-cli-linux.sh clean     delete what it made on the host
# Settings: BUREAU_CI_HOST (ssh host, default docker-server),
#           BUREAU_CLI_DIR (remote directory and image name, relative to its home, default bureau-cli-linux)
#           JOBS (compiler jobs, default 3)
set -euo pipefail
cd "$(dirname "$0")/.."

HOST="${BUREAU_CI_HOST:-docker-server}"
DIR="${BUREAU_CLI_DIR:-bureau-cli-linux}"
[[ $DIR =~ ^[a-z0-9][a-z0-9-]{0,40}$ ]] || { echo "bad BUREAU_CLI_DIR" >&2; exit 1; }
OUT=CLI/.build/linux

if [[ ${1:-} == clean ]]; then
  ssh "$HOST" "rm -rf ~/$DIR; docker image rm -f $DIR:build $DIR:emulator $DIR:empty >/dev/null 2>&1 || true"
  exit
fi

rsync -az --delete --exclude '.build*' --exclude .swiftpm ./Packages ./CLI "$HOST:$DIR/"
echo "==> building on $HOST (the first time takes a while; its .build folder is kept)"
ssh "$HOST" "set -e; cd ~/$DIR; rm -rf out; mkdir out
  docker build -q -f CLI/Dockerfile -t $DIR:build CLI > build.log 2>&1
  for arch in x86_64 aarch64; do
    docker run --rm -v \"\$PWD:/src\" -w /src/CLI $DIR:build sh -ec \"
      swift build -c release --product bureau --swift-sdk \$arch-swift-linux-musl --jobs ${JOBS:-3} -Xcc -I/sqlite/include -Xlinker -L/sqlite/\$arch
      cp .build/\$arch-swift-linux-musl/release/bureau /src/out/bureau-linux-\$arch
      llvm-objcopy --strip-all /src/out/bureau-linux-\$arch\" >> build.log 2>&1
  done" || {
  ssh "$HOST" "grep -E 'error:|ERROR' ~/$DIR/build.log | sort -u | head -40" >&2
  echo "Failed; full log: ssh $HOST cat $DIR/build.log" >&2
  exit 1
}

# In a container with nothing in it: no shell, no libraries, no certificates. Without a key, `status` must say so (exit 3).
echo "==> checking"
ssh "$HOST" "set -e; cd ~/$DIR/out
  printf 'FROM scratch\nLABEL x=y\n' | docker build -q -t $DIR:empty - >/dev/null
  docker image inspect $DIR:emulator >/dev/null 2>&1 || printf 'FROM debian:stable-slim\nRUN apt-get update -qq && apt-get install -y -qq --no-install-recommends qemu-user\n' | docker build -q -t $DIR:emulator - >/dev/null
  check() { code=0; docker run --rm --network none -v \"\$PWD:/b:ro\" \"\$@\" status || code=\$?; [ \$code = 3 ] || { echo \"exit \$code\" >&2; exit 1; }; }
  check --entrypoint /b/bureau-linux-x86_64 $DIR:empty
  check $DIR:emulator qemu-aarch64 /b/bureau-linux-aarch64
  sha256sum bureau-linux-* > SHA256SUMS; cat SHA256SUMS"
mkdir -p "$OUT"
rsync -az "$HOST:$DIR/out/" "$OUT/"
ls -l "$OUT"
