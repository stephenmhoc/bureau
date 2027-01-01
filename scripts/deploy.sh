#!/usr/bin/env bash
# Deploys bureau-server to docker-server behind its Cloudflare Tunnel, with its backup sidecar.
#
#   scripts/deploy.sh up [--tag v1.2.3]   build bureau-server:prod and bureau-backup:prod from this checkout on the
#                                 host (or, with --tag or BUREAU_IMAGE_TAG, pull that tag of both from GHCR instead),
#                                 make secrets if missing, start server + tunnel + backup. Takes a backup first when
#                                 backups are set up (--skip-backup doesn't), keeps the images it replaces for
#                                 `rollback`, and fails if the server doesn't answer afterwards
#   scripts/deploy.sh rollback    go back to the images and compose file before the last `up` (again: forward). The
#                                 database stays as it is. New apps' changes may then be refused (docs/RELEASING.md);
#                                 it says so and asks first, or --yes doesn't ask
#   scripts/deploy.sh status      containers, the last backup's age and the public health check
#   scripts/deploy.sh logs        recent logs from all containers
#   scripts/deploy.sh backup-now  take one encrypted backup now (needs /opt/bureau/secrets/backup.env; docs/BACKUPS.md)
#   scripts/deploy.sh new-token <device> [--print] [--replace]   add a device; print its setup link and copy it to
#                                 the clipboard (--print leaves that alone). A name in use gets a number, so
#                                 every device keeps working; --replace gives that device a new token instead
#   scripts/deploy.sh setup-code  print a one-time bureau://connect setup link (first device, or recovery)
#   scripts/deploy.sh agents-web setup|tunnel|remove|status   the addresses for agents in someone's cloud, through Tailscale
#                                 Funnel and the tunnel
#                                 (scripts/agents-web.sh; docs/ARCHITECTURE.md, "Plain /mcp")
#   scripts/deploy.sh key-config  the server's key config (base64) and fingerprint, read over SSH, for pinning
#
# The tunnel token is read once from the Cloudflare API with the `cf` CLI and written straight to the host
# (0600); it never touches this repo or the terminal. Set BUREAU_TUNNEL_ID to the tunnel's id.
set -euo pipefail

HOST=${BUREAU_HOST:-docker-server}
DIR=/opt/bureau
IMAGE=bureau-server:prod
BACKUP_IMAGE=bureau-backup:prod
NEXT=next           # the tag of both images while a deploy is being prepared; nothing running uses it
ROLLBACK=rollback   # the tag of both images before the last deploy
REGISTRY=ghcr.io/stephenmhoc
URL=${BUREAU_URL:-https://bureau.merimerimeri.com}
TUNNEL_ID=${BUREAU_TUNNEL_ID:-8396498d-b7ab-4656-b9db-9019b4c7afc0}
cd "$(dirname "$0")/.."

build() {
  ssh "$HOST" "mkdir -p '$DIR/src'"
  rsync -az --delete --exclude .build --exclude .git --exclude design --exclude DerivedData \
    --exclude build --exclude .dev --exclude .swiftpm --exclude '*.xcodeproj' ./ "$HOST:$DIR/src/"
  ssh "$HOST" "cd '$DIR/src' && docker build --progress=plain -f Server/Dockerfile -t bureau-server:$NEXT . > ../build.log 2>&1" || {
    ssh "$HOST" "grep -E 'error:|ERROR' '$DIR/build.log' | sort -u | head -20" >&2
    echo "build failed; full log: ssh $HOST cat $DIR/build.log" >&2
    exit 1
  }
  ssh "$HOST" "cd '$DIR/src' && docker build --progress=plain -t bureau-backup:$NEXT deploy/backup > ../build-backup.log 2>&1" || {
    echo "building $BACKUP_IMAGE failed; full log: ssh $HOST cat $DIR/build-backup.log" >&2
    exit 1
  }
}

# A release from GitHub Actions (.github/workflows/server-image.yml) instead of a local build.
pull_tag() {
  local tag=$1
  [[ $tag =~ ^[A-Za-z0-9._-]{1,64}$ ]] || { echo "not an image tag: $tag" >&2; exit 1; }
  echo "pulling $REGISTRY/bureau-server:$tag and $REGISTRY/bureau-backup:$tag on $HOST"
  ssh "$HOST" "set -e; mkdir -p '$DIR'
    docker pull -q $REGISTRY/bureau-server:$tag && docker tag $REGISTRY/bureau-server:$tag bureau-server:$NEXT
    docker pull -q $REGISTRY/bureau-backup:$tag && docker tag $REGISTRY/bureau-backup:$tag bureau-backup:$NEXT" || {
    echo "pull failed; is the tag published, and can $HOST read GHCR? (docs/BACKUPS.md, Images from GHCR)" >&2
    exit 1
  }
}

secrets() {
  ssh "$HOST" "set -e; cd '$DIR'; mkdir -p data secrets; chmod 711 secrets
    if [ ! -f secrets/server.key ]; then
      chown 10001:10001 secrets
      docker run --rm --user 10001:10001 -v '$DIR/secrets':/secrets bureau-server:$NEXT keygen /secrets/server.key >/dev/null
    fi
    [ -f secrets/devices.json ] || printf '{\"devices\":[]}\n' > secrets/devices.json"
  if ! ssh "$HOST" "test -s '$DIR/secrets/tunnel.env'"; then
    command -v cf >/dev/null || { echo "the cf CLI is needed to fetch the tunnel token" >&2; exit 1; }
    cf tunnels token get "$TUNNEL_ID" 2>/dev/null | python3 -c '
import sys, json
t = sys.stdin.read().strip()
try:
    v = json.loads(t[t.index("{") if "{" in t else 0:]) if t.startswith("{") else t
    if isinstance(v, dict): v = v.get("result", v.get("token"))
except Exception:
    v = t
v = str(v).strip().strip("\"")
assert len(v) > 40, "no tunnel token"
print("TUNNEL_TOKEN=" + v)' | ssh "$HOST" "umask 077; cat > '$DIR/secrets/tunnel.env'"
  fi
  # The server's own files are its user's; the tunnel's and the backups' settings are root's, read only by compose.
  ssh "$HOST" "cd '$DIR' && chown -R 10001:10001 data && chown 0:0 secrets && chmod 711 secrets && chmod 600 secrets/* &&
    for f in secrets/*; do case \$f in */server.key|*/devices.json|*/apns.p8) chown 10001:10001 \$f ;; *) chown 0:0 \$f ;; esac || exit 1; done"
}

# A backup of the database as it is, before anything touches it. Nothing to do on a host without backups.
backup_first() {
  local configured
  configured=$(ssh "$HOST" "if [ -s '$DIR/secrets/backup.env' ]; then echo yes; else echo no; fi")
  if [[ $configured != yes ]]; then echo "backups aren't set up, so none is taken first (docs/BACKUPS.md)"; return; fi
  echo "taking a backup first"
  ssh "$HOST" "docker exec bureau-backup backup.sh once" || {
    echo "the backup failed, or its container isn't running, so nothing was deployed; see: $0 logs. To deploy anyway: $0 up --skip-backup" >&2; exit 1; }
}

public_health() { curl -s -m 10 -o /dev/null -w '%{http_code}' "$URL/healthz" || true; }

# Waits for the server to answer through the tunnel, for a minute or so.
wait_healthy() {
  for _ in {1..30}; do
    [[ $(public_health) == 200 ]] && return
    sleep 2
  done
  return 1
}

# Tags what's running as the version to roll back to, unless this deploy changes nothing or what's running is broken:
# then the version kept before is the better one.
keep_previous() {
  # A few tries: one dropped request on the way there says nothing about the server.
  local answers=0
  for _ in 1 2 3 4 5; do
    if [[ $(public_health) == 200 ]]; then answers=1; break; fi
    sleep 2
  done
  (( answers )) || { echo "the running server isn't answering, so it isn't kept for rollback"; return; }
  ssh "$HOST" "set -e; cd '$DIR'
    s=\$(docker inspect -f '{{.Image}}' bureau-server 2>/dev/null) && b=\$(docker inspect -f '{{.Image}}' bureau-backup 2>/dev/null) || exit 0
    [ \"\$s\" = \"\$(docker image inspect -f '{{.Id}}' bureau-server:$NEXT)\" ] && [ \"\$b\" = \"\$(docker image inspect -f '{{.Id}}' bureau-backup:$NEXT)\" ] &&
      cmp -s docker-compose.yml docker-compose.yml.new && exit 0
    docker tag \"\$s\" bureau-server:$ROLLBACK; docker tag \"\$b\" bureau-backup:$ROLLBACK
    cp docker-compose.yml docker-compose.yml.rollback"
}

# Swaps the running version and the one kept, so doing it twice changes nothing.
rollback() {
  ssh "$HOST" "set -e; cd '$DIR'
    for i in bureau-server bureau-backup; do
      docker image inspect \$i:$ROLLBACK >/dev/null 2>&1 || { echo \"no \$i:$ROLLBACK here: nothing to go back to\" >&2; exit 1; }
    done
    [ -f docker-compose.yml.rollback ]
    for i in bureau-server bureau-backup; do
      now=\$(docker inspect -f '{{.Image}}' \$i 2>/dev/null || docker image inspect -f '{{.Id}}' \$i:prod); before=\$(docker image inspect -f '{{.Id}}' \$i:$ROLLBACK)
      docker tag \"\$before\" \$i:prod; docker tag \"\$now\" \$i:$ROLLBACK
    done
    mv docker-compose.yml docker-compose.yml.new; mv docker-compose.yml.rollback docker-compose.yml; mv docker-compose.yml.new docker-compose.yml.rollback
    docker compose up -d --force-recreate --quiet-pull"
}

status() {
  ssh "$HOST" "cd '$DIR' && docker compose ps -a --format '{{.Name}} {{.Status}}'
    echo \"backups: \$(docker exec bureau-backup backup.sh health 2>/dev/null || true)\""
  echo "public /healthz: $(public_health)"
}

deploy() {
  # Made by us, not by Docker as root, so `release-mac.sh publish` can copy into it. Readable by the server's user.
  ssh "$HOST" "cd '$DIR' && docker tag bureau-server:$NEXT $IMAGE && docker tag bureau-backup:$NEXT $BACKUP_IMAGE &&
    mv docker-compose.yml.new docker-compose.yml && mkdir -p releases/mac && chmod 755 releases releases/mac && docker compose up -d --force-recreate --quiet-pull"
}

key_config() {
  ssh "$HOST" "docker run --rm --user 10001:10001 -e BUREAU_KEY_FILE=/secrets/server.key -v '$DIR/secrets/server.key':/secrets/server.key:ro $IMAGE key-config"
}

# The setup link carries the token, so it's as good as a password: printed because the owner asked for that, and kept in
# the terminal's scrollback, or an agent's transcript if one runs this. It never goes to a file or a log.
new_token() {
  local device="" print=0 replace=0 token key link names n=2
  for arg in "$@"; do
    case $arg in
      --print) print=1 ;;
      --replace) replace=1 ;;
      -*) echo "unknown option $arg" >&2; exit 1 ;;
      *) [[ -z $device ]] || { echo "one device name only" >&2; exit 1; }; device=$arg ;;
    esac
  done
  [[ -n $device ]] || { echo "usage: $0 new-token <device> [--print] [--replace]" >&2; exit 1; }
  [[ $device =~ ^[a-z0-9-]{1,40}$ ]] || { echo "device names are lowercase letters, digits and dashes" >&2; exit 1; }
  # Read the key config first, so a failure there doesn't leave a new token nobody has.
  # bureau://connect?u=<server url>&k=<key config, base64url>&t=<token>&d=<device name>: one paste sets up the device.
  key=$(key_config | sed -n 's/^key config: *//p' | tr '+/' '-_' | tr -d '=\n')
  [[ -n $key ]] || { echo "couldn't read the key config for the setup link; run: $0 key-config" >&2; exit 1; }
  # A token for a name in use would take the place of that device's, and it would stop syncing.
  names=$(ssh "$HOST" "docker exec bureau-server BureauServer admin devices" | cut -f1)
  if (( replace )); then
    grep -qxF -- "$device" <<< "$names" || { echo "there's no device called $device to replace" >&2; exit 1; }
    echo "$device gets a new token; whatever uses its old one stops syncing" >&2
  elif grep -qxF -- "$device" <<< "$names"; then
    while grep -qxF -- "${device:0:37}-$n" <<< "$names"; do n=$((n + 1)); done
    echo "there's already a device called $device, so this one is ${device:0:37}-$n (--replace gives $device a new token instead)" >&2
    device=${device:0:37}-$n
  fi
  # The running server writes the token to its database and prints it, one line, so no restart is needed.
  token=$(ssh "$HOST" "docker exec bureau-server BureauServer admin new-token '$device'")
  [[ $token =~ ^[A-Za-z0-9_-]{20,}$ ]] || { unset token; echo "the server didn't return a token" >&2; exit 1; }
  link=$(printf 'bureau://connect?u=%s&k=%s&t=%s&d=%s' "$URL" "$key" "$token" "$device")
  unset token
  # Only the link on stdout, so it can be piped.
  printf '%s\n' "$link"
  if (( ! print )) && command -v pbcopy >/dev/null; then
    printf '%s' "$link" | pbcopy
    echo "copied to the clipboard; it gives $device full access, so keep it private" >&2
  fi
}

case "${1:-}" in
  up)
    shift; tag=${BUREAU_IMAGE_TAG:-} backup=1
    while (( $# )); do
      case $1 in
        --tag) tag=${2:?--tag needs a tag}; shift 2 ;;
        --tag=*) tag=${1#--tag=}; shift ;;
        --skip-backup) backup=0; shift ;;
        *) echo "unknown option $1" >&2; exit 1 ;;
      esac
    done
    if (( backup )); then backup_first; fi
    if [[ -n $tag ]]; then pull_tag "$tag"; else build; fi
    secrets
    # The second does nothing unless the host's .env names it. It's sent first: Compose reads both.
    scp -q deploy/docker-compose.agents.yml "$HOST:$DIR/docker-compose.agents.yml"
    scp -q deploy/docker-compose.yml "$HOST:$DIR/docker-compose.yml.new"
    keep_previous; deploy
    if wait_healthy; then status; else
      status
      echo "the server isn't answering. $0 logs says why; $0 rollback goes back to the version before" >&2; exit 1
    fi ;;
  rollback)
    echo "Going back to an older server: it refuses what newer apps send that it doesn't know, such as new fields and
images. Those changes stay on the device that made them, marked as refused, until the server goes forward again.
See \"Going back to an older server\" in docs/RELEASING.md." >&2
    if [[ ${2:-} != --yes && -t 0 ]]; then
      read -r -p "Go back anyway? [y/N] " answer
      [[ $answer == [yY]* ]] || { echo "nothing changed" >&2; exit 1; }
    fi
    rollback
    if wait_healthy; then
      status
      # The addresses for agents are in .env and at Cloudflare, which don't go back. One from before 0.9.1 knows only the Funnel's.
      scripts/agents-web.sh status || echo "agents on the web don't get through as set up. If it's the tunnel: $0 agents-web tunnel off" >&2
    else status; echo "the server isn't answering; see: $0 logs" >&2; exit 1; fi ;;
  backup-now)
    ssh "$HOST" "cd '$DIR' && docker compose exec -T backup backup.sh once" ;;
  status) status ;;
  logs) ssh "$HOST" "cd '$DIR' && docker compose logs --tail 50" ;;
  new-token) shift; new_token "$@" ;;
  setup-code) ssh "$HOST" "docker exec bureau-server BureauServer admin issue-setup-code" ;;
  key-config) key_config ;;
  agents-web) shift; exec scripts/agents-web.sh "$@" ;;
  *) sed -n '2,25p' "$0"; exit 1 ;;
esac
