#!/bin/sh
# Encrypted backups of bureau-server's SQLite database to an S3-compatible bucket (Cloudflare R2, or MinIO in tests).
#
#   backup.sh            every BACKUP_INTERVAL_SECONDS (default 3600), take a backup; the sidecar's default command
#   backup.sh once       take one backup now (scripts/deploy.sh backup-now)
#   backup.sh restore    for the restore drill: read KEY=VALUE settings, a line `---AGE-IDENTITY---` and an age
#                        identity on stdin, download the newest backup, decrypt it and unpack it into /restore
#
# Each run: VACUUM INTO a snapshot from a read-only connection (the server keeps the database open), check its
# integrity, write manifest.json (time, record counts by type, the last oplog sequence, oplog and revision row
# counts), tar both, encrypt with age to BACKUP_AGE_RECIPIENT and upload as <prefix>bureau-<UTC time>.tar.age.
# Then delete backups older than BACKUP_RETENTION_DAYS (default 30) by the time in their name, never the newest.
# Plaintext stays in this container's /tmp (a tmpfs) and is deleted after each run.
#
# Settings (environment only):
#   BACKUP_AGE_RECIPIENT         age public key(s), space separated (required)
#   BACKUP_S3_ENDPOINT           e.g. https://<account-id>.r2.cloudflarestorage.com (required)
#   BACKUP_S3_BUCKET             (required)
#   BACKUP_S3_ACCESS_KEY_ID, BACKUP_S3_SECRET_ACCESS_KEY   (required)
#   BACKUP_S3_PREFIX (default bureau/), BACKUP_S3_REGION (default auto), BACKUP_S3_PROVIDER (default Cloudflare)
#   BACKUP_INTERVAL_SECONDS (default 3600), BACKUP_RETENTION_DAYS (default 30), BUREAU_DB (default /data/bureau.sqlite)
#
# Logs carry only times, sizes, counts and errors: never contents, keys or credentials.
set -eu
# shellcheck disable=SC3040  # busybox sh has pipefail
set -o pipefail

DB=${BUREAU_DB:-/data/bureau.sqlite}
INTERVAL=${BACKUP_INTERVAL_SECONDS:-3600}
RETENTION_DAYS=${BACKUP_RETENTION_DAYS:-30}
LOCK=/tmp/bureau-backup.lock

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
}

# Backup names sorted oldest first: bureau-YYYYMMDDTHHMMSSZ.tar.age.
list_backups() {
  rclone lsf --files-only --include 'bureau-*.tar.age' "$REMOTE" | grep -E '^bureau-[0-9]{8}T[0-9]{6}Z\.tar\.age$' | sort
}

# 20261220T130000Z -> 20261220130000, for numeric comparison.
stamp_digits() { printf '%s' "$1" | sed -E 's/^bureau-([0-9]{8})T([0-9]{6})Z\.tar\.age$/\1\2/'; }

size_of() { wc -c < "$1" | tr -d ' '; }

backup_once() {
  mkdir "$LOCK" 2>/dev/null || { log "another backup is running; skipped"; return 1; }
  work=$(mktemp -d /tmp/bureau-backup.XXXXXX)
  # Plaintext never outlives the run, whatever happens.
  trap 'rm -rf "$work"; rmdir "$LOCK" 2>/dev/null || true' EXIT INT TERM
  chmod 700 "$work"
  started=$(date -u +%s)
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  name="bureau-$stamp.tar.age"

  [ -f "$DB" ] || { log "no database at $DB"; return 1; }
  # -readonly: the data directory can be mounted read-only. The busy timeout waits out the server's writes.
  sqlite3 -readonly -cmd '.timeout 60000' "$DB" "VACUUM INTO '$work/bureau.sqlite'" >/dev/null
  check=$(sqlite3 "$work/bureau.sqlite" 'PRAGMA integrity_check' | head -1)
  [ "$check" = ok ] || { log "the snapshot failed its integrity check; not uploaded"; return 1; }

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
  rm -f "$work/bureau.sqlite" "$work/manifest.json"
  rclone copyto --retries 3 "$work/$name" "$REMOTE$name"
  log "uploaded $name: $(size_of "$work/$name") bytes encrypted, $total records, $(( $(date -u +%s) - started ))s"

  prune
}

# Deletes backups whose name is older than the retention period, but never the newest one.
prune() {
  cutoff=$(date -u -d "@$(( $(date -u +%s) - RETENTION_DAYS * 86400 ))" +%Y%m%d%H%M%S)
  all=$(list_backups)
  newest=$(printf '%s\n' "$all" | tail -1)
  deleted=0
  for b in $all; do
    [ "$b" = "$newest" ] && continue
    if [ "$(stamp_digits "$b")" -lt "$cutoff" ]; then
      rclone deletefile "$REMOTE$b" && deleted=$((deleted + 1))
    fi
  done
  log "retention: $(printf '%s\n' "$all" | grep -c . || true) backups, $deleted older than $RETENTION_DAYS days deleted"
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
  check=$(sqlite3 -readonly "$out/bureau.sqlite" 'PRAGMA integrity_check' | head -1)
  [ "$check" = ok ] || { log "the restored database failed its integrity check"; return 1; }
  log "restored $latest ($(size_of "$out/bureau.sqlite") bytes)"
  printf 'backup=%s\n' "$latest"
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
  *) sed -n '2,8p' "$0" >&2; exit 2 ;;
esac
