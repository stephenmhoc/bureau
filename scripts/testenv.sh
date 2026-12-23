#!/usr/bin/env bash
# Manage the test bureau-server on the Docker host, for end-to-end tests.
#   scripts/testenv.sh up       build the image from Server/Dockerfile, generate secrets if needed,
#                               start the server, open the tunnel, write .dev/testenv.env
#   scripts/testenv.sh down     stop the server and close the tunnel (keeps data and secrets)
#   scripts/testenv.sh status   show the container, the tunnel and /healthz
#   scripts/testenv.sh logs [N] show the last N log lines (default 100)
#   scripts/testenv.sh tunnel   reopen just the tunnel, e.g. after the Mac slept
#   scripts/testenv.sh destroy  stop it and delete everything it made on the host, and .dev/testenv.env
# Settings: BUREAU_TEST_HOST (ssh host, default docker-server),
#           BUREAU_TEST_NAME (compose project and container, default bureau-testenv; another name gets its own
#                             image bureau-server:<name without bureau->, and .dev/<that>.env instead of testenv.env),
#           BUREAU_TEST_PORT (loopback port on the host and here, default 2380),
#           BUREAU_TEST_DIR  (remote directory, default /opt/bureau-testenv),
#           BUREAU_TEST_RESTORE (at `up`: a SQLite file on the host to start from, copied to the data directory;
#                             with the `blobs` folder beside it, if any. Replaces any data there. The restore drill
#                             uses it.)
#           BUREAU_WAIT_SECONDS, LOG_LEVEL (passed to the server)
# It has a made-up tablet folder (testenv/remarkable.py) to bring handwritten pages in from, except when restoring.
# Secrets (the server's X25519 key and a test device token) are made on the host at `up` and
# never enter the repo. .dev/ is gitignored.
set -euo pipefail
cd "$(dirname "$0")/.."

HOST="${BUREAU_TEST_HOST:-docker-server}"
NAME="${BUREAU_TEST_NAME:-bureau-testenv}"
DIR="${BUREAU_TEST_DIR:-/opt/bureau-testenv}"
PORT="${BUREAU_TEST_PORT:-2380}"
RESTORE="${BUREAU_TEST_RESTORE:-}"
[[ $NAME =~ ^[a-z0-9][a-z0-9-]{0,40}$ && $PORT =~ ^[0-9]{2,5}$ ]] || { echo "bad BUREAU_TEST_NAME or BUREAU_TEST_PORT" >&2; exit 1; }
SHORT=${NAME#bureau-}
URL=http://localhost:$PORT
IMAGE=bureau-server:$SHORT
PIDFILE=.dev/$SHORT-tunnel.pid
ENVFILE=.dev/$SHORT.env
mkdir -p .dev

tunnel_up() { [[ -f $PIDFILE ]] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; }

open_tunnel() {
  tunnel_up && return
  ssh -f -N -o ExitOnForwardFailure=yes -L "$PORT:127.0.0.1:$PORT" "$HOST"
  pgrep -f "ssh -f -N .*$PORT:127.0.0.1:$PORT" | tail -1 > "$PIDFILE"
}

close_tunnel() {
  tunnel_up && kill "$(cat "$PIDFILE")" || true
  rm -f "$PIDFILE"
}

wait_ready() {
  printf 'waiting for %s' "$NAME"
  for _ in $(seq 1 40); do
    if curl -sf -o /dev/null "$URL/healthz"; then echo ' ready'; return; fi
    printf '.'; sleep 3
  done
  echo; echo "$NAME didn't come up. Check: scripts/testenv.sh logs" >&2
  exit 1
}

require_server() {
  [[ -f Server/Dockerfile ]] && return
  echo "Server/Dockerfile doesn't exist yet, so there's no bureau-server image to run." >&2
  echo "It lands with the server in M0/M1; until then the test environment can't start." >&2
  exit 1
}

build() {
  echo "==> building $IMAGE on $HOST"
  ssh "$HOST" "mkdir -p '$DIR/src'"
  rsync -az --delete --exclude .build --exclude .git --exclude design --exclude DerivedData \
    --exclude build --exclude .dev --exclude .swiftpm --exclude '*.xcodeproj' ./ "$HOST:$DIR/src/"
  ssh "$HOST" "cd '$DIR/src' && docker build --progress=plain -f Server/Dockerfile -t $IMAGE . > ../build.log 2>&1" || {
    ssh "$HOST" "grep -E 'error:|ERROR' '$DIR/build.log' | sort -u | head -20" >&2
    echo "Building $IMAGE failed; full log: ssh $HOST cat $DIR/build.log" >&2
    exit 1
  }
}

# Starts from a copy of a database on the host, such as a restored backup.
restore() {
  [[ -n $RESTORE ]] || return 0
  echo "==> starting from $RESTORE"
  ssh "$HOST" "set -e; cd '$DIR'; test -f '$RESTORE'; mkdir -p data
    if [ -f docker-compose.yml ]; then docker compose -p '$NAME' down >/dev/null 2>&1 || true; fi
    rm -rf data/bureau.sqlite data/bureau.sqlite-* data/blobs
    cp '$RESTORE' data/bureau.sqlite; if [ -d \"\$(dirname '$RESTORE')/blobs\" ]; then cp -R \"\$(dirname '$RESTORE')/blobs\" data/blobs; fi
    chown -R 10001:10001 data; chmod 600 data/bureau.sqlite"
}

# Generates the server key and one test device token on the host, once; `destroy` deletes them.
secrets() {
  ssh "$HOST" "set -e; cd '$DIR'; mkdir -p data secrets; chmod 700 secrets
    if [ ! -f secrets/server.key ]; then
      chown 10001:10001 secrets
      docker run --rm --user 10001:10001 -v '$DIR/secrets':/secrets $IMAGE keygen /secrets/server.key >/dev/null
    fi
    if [ ! -f secrets/device.token ]; then
      token=bud_\$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
      printf %s \"\$token\" > secrets/device.token
      hash=\$(printf %s \"\$token\" | sha256sum | cut -d' ' -f1)
      printf '{\"devices\":[{\"name\":\"testenv\",\"tokenSHA256\":\"%s\"}]}\n' \"\$hash\" > secrets/devices.json
    fi
    chown -R 10001:10001 data secrets; chmod 600 secrets/*"
}

# The pages of a tablet that never was.
tablet() {
  local made
  made=$(mktemp -d)
  python3 testenv/remarkable.py "$made/remarkable"
  rsync -a --delete "$made/remarkable" "$HOST:$DIR/"
  rm -rf "$made"
  ssh "$HOST" "chmod -R a+rX '$DIR/remarkable'"
}

deploy() {
  local remarkable=/remarkable
  if [[ -n $RESTORE ]]; then remarkable=; else tablet; fi
  scp -q testenv/docker-compose.yml "$HOST:$DIR/docker-compose.yml"
  ssh "$HOST" "cd '$DIR' && BUREAU_TEST_NAME='$NAME' BUREAU_TEST_PORT='$PORT' BUREAU_TEST_IMAGE='$IMAGE' BUREAU_TEST_REMARKABLE='$remarkable' BUREAU_WAIT_SECONDS='${BUREAU_WAIT_SECONDS:-50}' LOG_LEVEL='${LOG_LEVEL:-info}' docker compose -p '$NAME' up -d --force-recreate --quiet-pull"
}

write_env() {
  local token
  token=$(ssh "$HOST" "cat '$DIR/secrets/device.token'")
  umask 077
  cat > "$ENVFILE" <<ENV
# Test-only credentials for the bureau-server on $HOST, written by scripts/testenv.sh up.
BUREAU_TEST_URL=$URL
BUREAU_TEST_DEVICE_TOKEN=$token
BUREAU_TEST_KEY_CONFIG=$(curl -sf "$URL/key-config" | base64 | tr -d '\n')
ENV
  echo "credentials: $ENVFILE"
}

case "${1:-}" in
  up)
    require_server; build; restore; secrets; deploy; open_tunnel; wait_ready; write_env ;;
  down)
    close_tunnel
    ssh "$HOST" "if [ -f '$DIR/docker-compose.yml' ]; then cd '$DIR' && docker compose -p '$NAME' down; fi" ;;
  status)
    ssh "$HOST" "if [ -f '$DIR/docker-compose.yml' ]; then cd '$DIR' && docker compose -p '$NAME' ps -a --format '{{.Name}} {{.Image}} {{.Status}}'; else echo 'not deployed'; fi"
    tunnel_up && echo "tunnel: open" || echo "tunnel: closed"
    curl -s -m 5 -o /dev/null -w "healthz at $URL: %{http_code}\n" "$URL/healthz" || true
    [[ -f $ENVFILE ]] && echo "credentials: $ENVFILE" || echo "credentials: missing" ;;
  logs)
    ssh "$HOST" "cd '$DIR' && docker compose -p '$NAME' logs --no-color --tail '${2:-100}'" ;;
  tunnel)
    open_tunnel; wait_ready ;;
  destroy)
    close_tunnel
    # Leaves nothing behind on the host: containers, the directory (data, secrets, source copy) and the image.
    ssh "$HOST" "if [ -f '$DIR/docker-compose.yml' ]; then cd '$DIR' && docker compose -p '$NAME' down -v --remove-orphans; fi
      rm -rf '$DIR'; docker image rm -f $IMAGE >/dev/null 2>&1 || true"
    rm -f "$ENVFILE" ;;
  *)
    sed -n '2,22p' "$0"; exit 1 ;;
esac
