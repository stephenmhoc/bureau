#!/usr/bin/env bash
# The monthly restore drill: restores the newest backup into a throwaway bureau-server and checks every record came back.
#
#   AGE_IDENTITY_FILE=~/bureau-backup.key scripts/restore-drill.sh [--env-file backup.env]
#   op read 'op://Private/Bureau backup key/private key' | scripts/restore-drill.sh --env-file backup.env
#
# On docker-server, inside the bureau-backup image (built here as bureau-backup:drill), it downloads the newest
# bureau-*.tar.age from the bucket, decrypts it and checks its integrity. Then it starts the restored database as
# bureau-drill (scripts/testenv.sh, port 2381, /opt/bureau-drill), mints a token for the device `drill`, pulls every
# record through the sealed API (Server/Tests/BureauServerTests/RestoreDrillTests.swift) and compares the counts by
# type with the backup's manifest. It also checks that the bucket has every image and file the database names, fetches 20
# of them (all with DRILL_BLOBS=all, or another number) and opens each through the server. It always removes the server, its image, the directory and the restored data.
#
# Bucket settings: the same BACKUP_S3_* variables as the sidecar (docs/BACKUPS.md), from the environment or from
# --env-file (KEY=VALUE lines; other lines are ignored). The age private key: the file in AGE_IDENTITY_FILE, or stdin.
# Settings and the key reach the host only through ssh's stdin and live only in the container's tmpfs; nothing
# secret is printed, written to disk here, or put on a command line.
set -euo pipefail
cd "$(dirname "$0")/.."

HOST=${BUREAU_DRILL_HOST:-docker-server}
export BUREAU_TEST_HOST=$HOST BUREAU_TEST_NAME=bureau-drill BUREAU_TEST_PORT=2381 BUREAU_TEST_DIR=/opt/bureau-drill
DIR=$BUREAU_TEST_DIR
URL=http://localhost:$BUREAU_TEST_PORT
IMAGE=bureau-backup:drill
# Tests only: a Docker network on the host to fetch from, such as one with a local S3 server.
NETWORK=${BUREAU_DRILL_NETWORK:-}
[[ $NETWORK =~ ^[A-Za-z0-9_.-]*$ ]] || { echo "bad BUREAU_DRILL_NETWORK" >&2; exit 1; }

envfile=""
while (( $# )); do
  case $1 in
    --env-file) envfile=${2:?--env-file needs a path}; shift 2 ;;
    --env-file=*) envfile=${1#--env-file=}; shift ;;
    *) sed -n '2,17p' "$0" >&2; exit 1 ;;
  esac
done

# The settings, as KEY=VALUE lines, from the file or the environment.
settings=""
if [[ -n $envfile ]]; then
  settings=$(grep -E '^BACKUP_(S3_[A-Z_]+|BLOBS_PREFIX)=' "$envfile" || true)
else
  for v in BACKUP_S3_ENDPOINT BACKUP_S3_BUCKET BACKUP_S3_PREFIX BACKUP_S3_ACCESS_KEY_ID BACKUP_S3_SECRET_ACCESS_KEY \
           BACKUP_S3_REGION BACKUP_S3_PROVIDER BACKUP_BLOBS_PREFIX; do
    [[ -n ${!v:-} ]] && settings+="$v=${!v}"$'\n'
  done
fi
for v in BACKUP_S3_ENDPOINT BACKUP_S3_BUCKET BACKUP_S3_ACCESS_KEY_ID BACKUP_S3_SECRET_ACCESS_KEY; do
  grep -q "^$v=." <<<"$settings" || { echo "missing $v (environment or --env-file)" >&2; exit 1; }
done

blobs=${DRILL_BLOBS:-20}
[[ $blobs =~ ^(all|[0-9]+)$ ]] || { echo "DRILL_BLOBS must be a number or all" >&2; exit 1; }
settings+=$'\n'"BACKUP_RESTORE_BLOBS=$blobs"

if [[ -n ${AGE_IDENTITY_FILE:-} ]]; then
  identity=$(cat "$AGE_IDENTITY_FILE")
elif [[ ! -t 0 ]]; then
  identity=$(cat)
else
  echo "give the age private key in AGE_IDENTITY_FILE or on stdin" >&2; exit 1
fi
grep -q '^AGE-SECRET-KEY-' <<<"$identity" || { echo "that isn't an age identity (AGE-SECRET-KEY-...)" >&2; exit 1; }

result=FAIL backup="?" detail="" log=""
cleanup() {
  local status=$?
  unset identity settings
  [[ -z $log ]] || rm -f "$log"
  scripts/testenv.sh destroy >/dev/null 2>&1 || true
  ssh "$HOST" "rm -rf '$DIR'; docker image rm -f $IMAGE >/dev/null 2>&1 || true" || true
  echo
  echo "restore drill: $result"
  echo "  backup:  $backup"
  [[ -n $detail ]] && printf '%s\n' "$detail"
  echo "  cleaned up $BUREAU_TEST_NAME, $DIR and the drill images on $HOST"
  [[ $result == PASS ]] || exit $(( status ? status : 1 ))
}
trap cleanup EXIT

echo "==> building $IMAGE on $HOST"
COPYFILE_DISABLE=1 tar --no-xattrs -C deploy/backup -cf - . | ssh "$HOST" "docker build -q -t $IMAGE - >/dev/null"

echo "==> fetching and decrypting the newest backup"
ssh "$HOST" "set -e; mkdir -p '$DIR/restore'; chown 10001:10001 '$DIR/restore'; chmod 700 '$DIR/restore'"
fetched=$(printf '%s\n---AGE-IDENTITY---\n%s\n' "$settings" "$identity" |
  ssh "$HOST" "docker run --rm -i ${NETWORK:+--network $NETWORK} --user 10001:10001 --read-only --tmpfs /tmp --cap-drop ALL \
    --security-opt no-new-privileges -v '$DIR/restore':/restore $IMAGE restore")
unset identity settings
backup=$(sed -n 's/^backup=//p' <<<"$fetched")
marked=$(sed -n 's/^marked=//p' <<<"$fetched")
blobs_named=$(sed -n 's/^blobs=//p' <<<"$fetched")
blobs_checked=$(sed -n 's/^blobs_checked=//p' <<<"$fetched")
# backup.sh refuses links; this checks again, on the host, where following one would read the host's files.
manifest=$(ssh "$HOST" "cd '$DIR/restore' && [ ! -L manifest.json ] && [ ! -L bureau.sqlite ] && cat manifest.json")
blob_ids=$(ssh "$HOST" "cd '$DIR/restore/blobs' && find . -type f" | sed 's|.*/||' | grep -E '^[0-9a-f]{64}$' | paste -sd, - || true)
expected=$(python3 -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1])["counts"]))' "$manifest")
detail=$(python3 - "$manifest" <<'PY'
import json, sys, datetime
m = json.loads(sys.argv[1])
created = datetime.datetime.strptime(m["created"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)
age = datetime.datetime.now(datetime.timezone.utc) - created
h, rem = divmod(int(age.total_seconds()), 3600)
print(f"  taken:   {m['created']} ({h}h {rem // 60}m ago)")
counts = ", ".join(f"{k} {v}" for k, v in sorted(m["counts"].items())) or "none"
print(f"  records: {sum(m['counts'].values())} ({counts})")
print(f"  oplog:   {m['rows']['oplog']} rows, last seq {m['maxOplogSeq']}; revisions: {m['rows']['revision']}")
PY
)

detail+=$'\n'"  images:  ${blobs_named:-0} images and files, all in the bucket; ${blobs_checked:-0} fetched"

if [[ $marked == yes ]]; then detail+=$'\n'"  marked:  yes, a server started on it knows it was restored"
else detail+=$'\n'"  marked:  NO. If it is unpacked by hand, run once before the server starts: cd /opt/bureau && docker compose run --rm server admin restored"; fi

echo "==> starting $BUREAU_TEST_NAME on the restored database"
BUREAU_TEST_RESTORE="$DIR/restore/bureau.sqlite" scripts/testenv.sh up

echo "==> pulling every record as the device drill"
token=$(ssh "$HOST" "docker exec $BUREAU_TEST_NAME BureauServer admin new-token drill")
[[ $token =~ ^[A-Za-z0-9_-]{20,}$ ]] || { unset token; detail+=$'\n'"  the server didn't mint a token"; exit 1; }
keyconfig=$(curl -sf "$URL/key-config" | base64 | tr -d '\n')
log=$(mktemp)
if (cd Server && BUREAU_DRILL_URL=$URL BUREAU_DRILL_KEY_CONFIG=$keyconfig BUREAU_DRILL_TOKEN=$token \
      BUREAU_DRILL_EXPECTED=$expected BUREAU_DRILL_BLOBS=$blob_ids swift test --filter RestoreDrill) >"$log" 2>&1; then
  grep -q 'drill: .* records in' "$log" && result=PASS
fi
unset token
detail+=$'\n'"$(grep -E '^drill: ' "$log" | sed 's/^/  /' || true)"
[[ $result == PASS ]] || detail+=$'\n'"$(grep -E 'error|failed|Expectation' "$log" | grep -v '^drill: ' | head -15 | sed 's/^/  /' || true)"
