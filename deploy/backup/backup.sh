#!/bin/sh
# Encrypted backups of bureau-server's SQLite database to an S3-compatible bucket (Cloudflare R2, or MinIO in tests).
#
#   backup.sh            every BACKUP_INTERVAL_SECONDS (default 3600), take a backup; the sidecar's default command
#   backup.sh once       take one backup now (scripts/deploy.sh backup-now)
#   backup.sh health     how long ago the last backup was uploaded; fails when that's too long (the healthcheck, and
#                        scripts/deploy.sh status)
#   backup.sh restore    for the restore drill: read KEY=VALUE settings, a line `---AGE-IDENTITY---` and an age
#                        identity on stdin, download the newest backup, decrypt it and unpack it into /restore
#
# Each run: VACUUM INTO a snapshot from a read-only connection (the server keeps the database open), check its
# integrity, mark it as a copy (the server that starts on it then knows it was restored), write manifest.json (time,
# record counts by type, the last oplog sequence, oplog and revision row counts), tar both, encrypt with age to
# BACKUP_AGE_RECIPIENT and upload as <prefix>bureau-<UTC time>.tar.age.
# Before the upload, copy the images and files the bucket doesn't have yet to <blobs prefix><id>, as they are: devices encrypted them,
# and their keys are only in the database. One that's in the bucket is never sent again.
# Then delete backups older than BACKUP_RETENTION_DAYS (default 30) by the time in their name, never the newest; and
# images and files the server deleted longer ago than that, which no backup left can name.
# Plaintext stays in this container's /tmp (a tmpfs) and is deleted after each run.
#
# Settings (environment only):
#   BACKUP_AGE_RECIPIENT         age public key(s), space separated (required)
#   BACKUP_S3_ENDPOINT           e.g. https://<account-id>.r2.cloudflarestorage.com (required)
#   BACKUP_S3_BUCKET             (required)
#   BACKUP_S3_ACCESS_KEY_ID, BACKUP_S3_SECRET_ACCESS_KEY   (required)
#   BACKUP_S3_PREFIX (default bureau/), BACKUP_S3_REGION (default auto), BACKUP_S3_PROVIDER (default Cloudflare)
#   BACKUP_BLOBS_PREFIX (default bureau-blobs/; not under BACKUP_S3_PREFIX, whose lifecycle rule deletes by age)
#   BACKUP_RESTORE_BLOBS (restore only: how many images and files to fetch and check, default 20, or `all`)
#   BACKUP_INTERVAL_SECONDS (default 3600), BACKUP_RETENTION_DAYS (default 30, at most 80), BUREAU_DB (default /data/bureau.sqlite)
#
# Logs carry only times, sizes, counts and errors: never contents, keys or credentials.
set -eu
# shellcheck disable=SC3040  # busybox sh has pipefail
set -o pipefail

DB=${BUREAU_DB:-/data/bureau.sqlite}
BLOBS=${BUREAU_BLOBS:-$(dirname "$DB")/blobs}
INTERVAL=${BACKUP_INTERVAL_SECONDS:-3600}
RETENTION_DAYS=${BACKUP_RETENTION_DAYS:-30}
LOCK=/tmp/bureau-backup.lock
# When the last upload succeeded, in seconds. A fresh container has none until its first backup, right after it starts.
LAST=/tmp/bureau-backup.last-success

log() { printf '%s backup: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }

S3_SETTINGS="BACKUP_S3_ENDPOINT BACKUP_S3_BUCKET BACKUP_S3_ACCESS_KEY_ID BACKUP_S3_SECRET_ACCESS_KEY"

# Names those of the given settings that are empty.
missing_settings() {
  for v in "$@"; do
    eval "[ -n \"\${$v:-}\" ]" || printf '%s ' "$v"
  done
}

# rclone reads its remote, "store", from the environment; nothing is written to disk.
configure_rclone() {
  export RCLONE_CONFIG=/dev/null
  export RCLONE_CONFIG_STORE_TYPE=s3
  export RCLONE_CONFIG_STORE_PROVIDER="${BACKUP_S3_PROVIDER:-Cloudflare}"
  export RCLONE_CONFIG_STORE_ENDPOINT="$BACKUP_S3_ENDPOINT"
  export RCLONE_CONFIG_STORE_REGION="${BACKUP_S3_REGION:-auto}"
  export RCLONE_CONFIG_STORE_ACCESS_KEY_ID="$BACKUP_S3_ACCESS_KEY_ID"
  export RCLONE_CONFIG_STORE_SECRET_ACCESS_KEY="$BACKUP_S3_SECRET_ACCESS_KEY"
  # A token scoped to one bucket can't create or list buckets, so never try.
  export RCLONE_CONFIG_STORE_NO_CHECK_BUCKET=true
  prefix=${BACKUP_S3_PREFIX-bureau/}
  case $prefix in ''|*/) ;; *) prefix="$prefix/" ;; esac
  REMOTE="store:$BACKUP_S3_BUCKET/$prefix"
  blobs_prefix=${BACKUP_BLOBS_PREFIX:-bureau-blobs/}
  case $blobs_prefix in */) ;; *) blobs_prefix="$blobs_prefix/" ;; esac
  case $blobs_prefix in "${prefix:-/}"*) log "BACKUP_BLOBS_PREFIX can't be inside BACKUP_S3_PREFIX"; return 1 ;; esac
  REMOTE_BLOBS="store:$BACKUP_S3_BUCKET/$blobs_prefix"
}

# Runs a query on a snapshot's blob table; nothing for one from before there were images.
blob_rows() {
  [ "$(sqlite3 -readonly "$1" "SELECT count(*) FROM sqlite_master WHERE name = 'blob'")" = 0 ] || sqlite3 -readonly "$1" "$2"
}

# The images and files, in the server's own layout: <first two digits>/<id>.
copy_blobs() {
  [ -d "$BLOBS" ] || return 0
  before=$(date -u +%s)
  rclone copy --retries 3 --ignore-existing --include '/[0-9a-f][0-9a-f]/*' "$BLOBS" "$REMOTE_BLOBS" || { log "copying images and files failed"; return 1; }
  log "images and files: $(find "$BLOBS" -path "$BLOBS/??/*" -type f | wc -l | tr -d ' ') here, in the bucket too, $(( $(date -u +%s) - before ))s"
}

delete_blobs() {
  # `$1` lists those no kept backup can still need. The bucket lock may refuse one for a while; the next run tries again.
  if [ -s "$1" ]; then
    rclone delete --files-from "$1" "$REMOTE_BLOBS" || log "some deleted images and files are still in the bucket; trying again next time"
  fi
}

# Backup names sorted oldest first: bureau-YYYYMMDDTHHMMSSZ.tar.age.
list_backups() {
  # An empty bucket is no error, though grep says so.
  rclone lsf --files-only --include 'bureau-*.tar.age' "$REMOTE" | { grep -E '^bureau-[0-9]{8}T[0-9]{6}Z\.tar\.age$' || true; } | sort
}

# 20261220T130000Z -> 20261220130000, for numeric comparison.
stamp_digits() { printf '%s' "$1" | sed -E 's/^bureau-([0-9]{8})T([0-9]{6})Z\.tar\.age$/\1\2/'; }

size_of() { wc -c < "$1" | tr -d ' '; }

backup_once() {
  # Held by this process, so it's released however it ends, even killed.
  exec 9>"$LOCK"
  flock -n 9 || { log "another backup is running; skipped"; return 1; }
  # What a killed run left behind, plaintext included.
  rm -rf /tmp/bureau-backup.??????
  work=$(mktemp -d /tmp/bureau-backup.XXXXXX)
  # Plaintext never outlives the run, whatever happens.
  trap 'rm -rf "$work"' EXIT INT TERM
  chmod 700 "$work"
  started=$(date -u +%s)
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  name="bureau-$stamp.tar.age"

  [ -f "$DB" ] || { log "no database at $DB"; return 1; }
  # -readonly: the data directory can be mounted read-only. The busy timeout waits out the server's writes.
  sqlite3 -readonly -cmd '.timeout 60000' "$DB" "VACUUM INTO '$work/bureau.sqlite'" >/dev/null
  check=$(sqlite3 "$work/bureau.sqlite" 'PRAGMA integrity_check' | head -1)
  [ "$check" = ok ] || { log "the snapshot failed its integrity check; not uploaded"; return 1; }
  # ServerStore.backupMark: a server started on this copy has its devices send back what they've seen since.
  sqlite3 "$work/bureau.sqlite" 'PRAGMA user_version = 1'

  sqlite3 "$work/bureau.sqlite" "SELECT json_object(
      'format', 1,
      'created', '$(date -u -d "@$started" +%Y-%m-%dT%H:%M:%SZ)',
      'name', '$name',
      'snapshotBytes', $(size_of "$work/bureau.sqlite"),
      'counts', (SELECT json_group_object(type, n) FROM (SELECT type, count(*) AS n FROM record GROUP BY type ORDER BY type)),
      'maxOplogSeq', (SELECT coalesce(max(seq), 0) FROM oplog),
      'rows', json_object('oplog', (SELECT count(*) FROM oplog), 'revision', (SELECT count(*) FROM revision)))" \
    > "$work/manifest.json"

  set --
  for r in $BACKUP_AGE_RECIPIENT; do set -- "$@" -r "$r"; done
  tar -C "$work" -cf - bureau.sqlite manifest.json | age "$@" -o "$work/$name"
  total=$(sqlite3 "$work/bureau.sqlite" 'SELECT count(*) FROM record')
  # By when the server deleted it, not by when it fell out of use: until then every backup names it as there.
  blob_rows "$work/bureau.sqlite" "SELECT substr(id, 1, 2) || '/' || id FROM blob WHERE removed_at IS NOT NULL
      AND removed_at < $(( (started - RETENTION_DAYS * 86400) * 1000 ))" > "$work/removed-blobs"
  rm -f "$work/bureau.sqlite" "$work/manifest.json"
  # After the snapshot and before its upload, so the newest backup only names what's in the bucket. If this fails the
  # database still goes, and the run counts as failed.
  blobs_ok=1
  copy_blobs || blobs_ok=0
  rclone copyto --retries 3 "$work/$name" "$REMOTE$name"
  log "uploaded $name: $(size_of "$work/$name") bytes encrypted, $total records, $(( $(date -u +%s) - started ))s"
  [ "$blobs_ok" = 1 ] || return 1
  date -u +%s > "$LAST"

  # The backups that named them go first. If one won't, the files wait too.
  if prune; then delete_blobs "$work/removed-blobs"; fi
}

# Says how old the last backup is. Fails when two runs in a row have been missed.
health() {
  # shellcheck disable=SC2086
  if [ -n "$(missing_settings BACKUP_AGE_RECIPIENT $S3_SETTINGS)" ]; then echo "backups aren't configured"; return 0; fi
  last=$(cat "$LAST" 2>/dev/null) || { echo "no backup since this container started"; return 1; }
  age=$(( $(date -u +%s) - last ))
  echo "last backup $((age / 60)) min ago"
  [ "$age" -le $((2 * INTERVAL + 900)) ]
}

# Deletes backups whose name is older than the retention period, but never the newest one. Fails if one is still there.
prune() {
  cutoff=$(date -u -d "@$(( $(date -u +%s) - RETENTION_DAYS * 86400 ))" +%Y%m%d%H%M%S)
  all=$(list_backups) && [ -n "$all" ] || return 1
  newest=$(printf '%s\n' "$all" | tail -1)
  deleted=0 stuck=0
  for b in $all; do
    [ "$b" = "$newest" ] && continue
    if [ "$(stamp_digits "$b")" -lt "$cutoff" ]; then
      if rclone deletefile "$REMOTE$b"; then deleted=$((deleted + 1)); else stuck=$((stuck + 1)); fi
    fi
  done
  log "retention: $(printf '%s\n' "$all" | grep -c . || true) backups, $deleted older than $RETENTION_DAYS days deleted, $stuck that couldn't be"
  [ "$stuck" = 0 ]
}

# The restore drill's half: settings and the age identity arrive on stdin and stay in this container's tmpfs.
restore() {
  out=/restore
  [ -d "$out" ] && [ -w "$out" ] || { log "mount a writable directory at $out"; return 1; }
  umask 077
  while IFS= read -r line; do
    case $line in
      ---AGE-IDENTITY---) break ;;
      BACKUP_*=*) export "${line?}" ;;
      ''|'#'*) ;;
      *) log "ignored a setting that isn't BACKUP_*" ;;
    esac
  done
  id=$(mktemp /tmp/age-identity.XXXXXX)
  trap 'rm -f "$id"' EXIT INT TERM
  cat > "$id"
  grep -q '^AGE-SECRET-KEY-' "$id" || { log "no age identity on stdin"; return 1; }
  # shellcheck disable=SC2086
  m=$(missing_settings $S3_SETTINGS); m=${m% }
  [ -z "$m" ] || { log "missing settings: $m"; return 1; }
  configure_rclone
  latest=$(list_backups | tail -1)
  [ -n "$latest" ] || { log "no backups in the bucket"; return 1; }
  rclone cat "$REMOTE$latest" | age -d -i "$id" | tar -C "$out" -xf - bureau.sqlite manifest.json
  rm -f "$id"
  # Anyone who can write to the bucket can encrypt to our public key, so what's inside isn't trusted: a link here would
  # point the drill at the host's own files.
  for f in bureau.sqlite manifest.json; do
    if [ -L "$out/$f" ] || [ ! -f "$out/$f" ]; then rm -rf "${out:?}/$f"; log "$f in $latest isn't a plain file"; return 1; fi
  done
  check=$(sqlite3 -readonly "$out/bureau.sqlite" 'PRAGMA integrity_check' | head -1)
  [ "$check" = ok ] || { log "the restored database failed its integrity check"; return 1; }
  log "restored $latest ($(size_of "$out/bureau.sqlite") bytes)"
  if [ "$(sqlite3 -readonly "$out/bureau.sqlite" 'PRAGMA user_version')" = 1 ]; then
    marked=yes
    log "it's marked as a copy: a server started on it knows it was restored"
  else
    marked=no
    # The file here is marked now, so it's safe to start a server on. The backup itself isn't.
    sqlite3 "$out/bureau.sqlite" 'PRAGMA user_version = 1'
    log "THE BACKUP WASN'T MARKED AS A COPY; $out/bureau.sqlite is now. If you unpack the backup any other way, run this once"
    log "before the server starts, or its devices lose changes:"
    log "    cd /opt/bureau && docker compose run --rm server admin restored"
  fi
  restore_blobs "$out"
  printf 'backup=%s\nmarked=%s\n' "$latest" "$marked"
}

# Checks the bucket holds every image and file the restored database names, then fetches some of them, or all, and
# checks each against its name, which is the SHA-256 of its bytes.
restore_blobs() {
  list=$(mktemp -d /tmp/blobs.XXXXXX)
  blob_rows "$1/bureau.sqlite" "SELECT substr(id, 1, 2) || '/' || id || ';' || bytes FROM blob WHERE removed_at IS NULL" | sort > "$list/want"
  if [ -s "$list/want" ]; then
    rclone lsf -R --files-only --format ps "$REMOTE_BLOBS" | sort > "$list/have"
    missing=$(comm -23 "$list/want" "$list/have" | wc -l | tr -d ' ')
    [ "$missing" = 0 ] || { log "$missing images and files aren't in the bucket, or not whole"; return 1; }
  fi
  n=${BACKUP_RESTORE_BLOBS:-20}
  if [ "$n" = all ]; then cp "$list/want" "$list/pick"; else shuf -n "$n" "$list/want" > "$list/pick"; fi
  mkdir -p "$1/blobs"
  # Names come from a database that isn't trusted either: only what a blob is called may become a path.
  cut -d';' -f1 "$list/pick" | grep -E '^[0-9a-f]{2}/[0-9a-f]{64}$' > "$list/files" || true
  if [ -s "$list/files" ]; then
    rclone copy --files-from "$list/files" "$REMOTE_BLOBS" "$1/blobs"
    while IFS= read -r f; do
      [ "$(sha256sum < "$1/blobs/$f" | cut -d' ' -f1)" = "${f#*/}" ] || { log "an image or file in the bucket is damaged"; return 1; }
    done < "$list/files"
  fi
  log "images and files: $(wc -l < "$list/want" | tr -d ' ') named, all in the bucket; $(wc -l < "$list/files" | tr -d ' ') fetched and checked"
  printf 'blobs=%s\nblobs_checked=%s\n' "$(wc -l < "$list/want" | tr -d ' ')" "$(wc -l < "$list/files" | tr -d ' ')"
  rm -rf "$list"
}

case "${1:-loop}" in
  once)
    # shellcheck disable=SC2086
    m=$(missing_settings BACKUP_AGE_RECIPIENT $S3_SETTINGS); m=${m% }
    [ -z "$m" ] || { log "backups aren't configured; missing: $m"; exit 1; }
    configure_rclone
    backup_once ;;
  loop)
    # shellcheck disable=SC2086
    m=$(missing_settings BACKUP_AGE_RECIPIENT $S3_SETTINGS); m=${m% }
    if [ -n "$m" ]; then
      log "backups aren't configured (missing: $m); idle until restarted with them"
      while :; do sleep 86400; done
    fi
    configure_rclone
    log "every ${INTERVAL}s, keeping ${RETENTION_DAYS} days"
    while :; do
      # A child process, so `set -e` holds inside the run and its trap cleans up after it.
      "$0" once || log "backup failed; next try in ${INTERVAL}s"
      sleep "$INTERVAL"
    done ;;
  restore) restore ;;
  health) health ;;
  *) sed -n '2,10p' "$0" >&2; exit 2 ;;
esac
