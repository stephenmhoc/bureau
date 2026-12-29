# Backups and the restore drill

The production server's database is backed up every hour by the `bureau-backup` sidecar
(`deploy/backup`), encrypted on docker-server with [age](https://age-encryption.org) and uploaded to a
Cloudflare R2 bucket. R2 only ever holds ciphertext; the private key is kept off the box, in 1Password.
Once a month, `scripts/restore-drill.sh` proves a backup can be restored.

## What a backup is

Every `BACKUP_INTERVAL_SECONDS` (3600) the sidecar:

1. takes a consistent snapshot with SQLite's `VACUUM INTO`, from a read-only connection to
   `/opt/bureau/data/bureau.sqlite` (mounted read-only), waiting out the server's writes;
2. runs `PRAGMA integrity_check` on the snapshot and stops if it isn't `ok`, then marks it as a copy
   (`PRAGMA user_version = 1`), so the server that starts on it knows it was restored;
3. writes `manifest.json`: the time, record counts by type, the last oplog sequence, and the row
   counts of `oplog` and `revision`;
4. copies images and files the bucket doesn't have yet from `/opt/bureau/data/blobs` to
   `bureau-blobs/<first two digits>/<id>`, as they are: devices encrypted them, and their keys are only in the
   database. A file is named after the hash of its bytes and never changes, so it's sent once, ever;
5. tars the snapshot and manifest, encrypts them with `age -r <public key>` and uploads
   `bureau/bureau-YYYYMMDDTHHMMSSZ.tar.age`, even if step 4 failed;
6. deletes backups older than `BACKUP_RETENTION_DAYS` (30) by the time in their name, never the newest;
7. deletes from the bucket the images and files the server itself deleted (30 days after the last note let go of
   them) longer ago than `BACKUP_RETENTION_DAYS`: every backup from before that has gone, so none names them.

A run counts as a success, for the container's health and for `deploy.sh`, only when the images and files have been
copied too.

Plaintext exists only in the container's tmpfs during a run. Logs carry times, sizes, counts and errors,
never contents or keys. Without `secrets/backup.env` the sidecar logs that backups aren't configured and
idles.

The container is healthy while the last upload is at most two intervals and 15 minutes old.
`scripts/deploy.sh status` prints that age. A restarted container starts counting from its first backup,
which it takes at once.

`scripts/deploy.sh up` takes a backup before it changes anything, and stops if that fails
(`--skip-backup` goes on without). It keeps the images and compose file it replaces, unless the running
server wasn't answering, and exits with an error if the new one doesn't answer within about a minute.
`scripts/deploy.sh rollback` goes back to them; a second time goes forward again. The database isn't
rolled back: to undo that, restore the backup.

## One-time setup (by hand)

Done on 2026-12-21, with the `cf` CLI (the token is `bureau-backups-sidecar`, limited to this bucket). To redo it, run
these yourself. They need a Cloudflare login with R2 access
(`cf` CLI, or the dashboard).

### 1. The bucket

```sh
cf r2 buckets create --name bureau-backups --location-hint enam
```

or in the dashboard: **R2 Object Storage → Create bucket**, name `bureau-backups`, Standard storage,
no public access (the default; leave the r2.dev domain off).

### 2. A lifecycle rule (backstop for the sidecar's own 30-day retention)

```sh
cf r2 buckets lifecycle replace bureau-backups --force --rules '[
  {"id": "expire-backups", "enabled": true, "conditions": {"prefix": "bureau/"},
   "deleteObjectsTransition": {"condition": {"type": "Age", "maxAge": 3024000}},
   "abortMultipartUploadsTransition": {"condition": {"type": "Age", "maxAge": 86400}}}
]'
cf r2 buckets lifecycle get bureau-backups
```

(`maxAge` is in seconds: 3024000 is 35 days.) In the dashboard: the bucket → **Settings → Object
lifecycle rules → Add rule**, prefix `bureau/`, delete objects 35 days after upload.

Keep the lifecycle longer than `BACKUP_RETENTION_DAYS`, so the sidecar, which never deletes the newest
backup, stays in charge; the rule only catches what the sidecar misses (for example if it stops).

### 2b. A bucket lock, so nobody on docker-server can delete the backups

On since 2026-12-22. The sidecar's token can delete, so without a lock whoever took over docker-server could take the
backups with it. The lock stops every deletion and overwrite for 29 days, whatever the token:

```sh
cf r2 buckets locks replace bureau-backups --force --rules '[
  {"id": "keep-backups", "enabled": true, "prefix": "bureau/", "condition": {"type": "Age", "maxAgeSeconds": 2505600}}
]'
cf r2 buckets locks get bureau-backups
```

- `replace` replaces every lock rule the bucket has. In the dashboard: the bucket → **Settings → Bucket lock rules**.
- It covers the backups already there, counting from when each was uploaded.
- **29 days, not 30.** The sidecar deletes a backup 30 days after the time in its name, which is a little before
  its upload. A 30-day lock would refuse those deletions (409, `ObjectLockedByBucketPolicy`) until the next run.
  Raise `BACKUP_RETENTION_DAYS` before raising the lock.
- **The lifecycle rule** still works: a lock wins over it, and 35 days is past the lock's 29.
- The sidecar's Object Read & Write token can't change a bucket's locks. That takes an Admin Read & Write token,
  so never keep one on docker-server.
- To empty or delete the bucket, remove the rule first (`replace` with `--rules '[]'`).

### 2c. A lock for images and files

They live under `bureau-blobs/`, which neither rule above covers, on purpose:

- **No lifecycle rule.** An image is uploaded once and may be shown for years, so nothing may delete it by age. The rule
  in step 2 names the prefix `bureau/`, which `bureau-blobs/` doesn't begin with. Check that no rule covers the whole bucket.
- **A lock of 29 days** is worth adding, for the same reason as 2b. `replace` replaces every rule, so give both:

```sh
cf r2 buckets locks replace bureau-backups --force --rules '[
  {"id": "keep-backups", "enabled": true, "prefix": "bureau/", "condition": {"type": "Age", "maxAgeSeconds": 2505600}},
  {"id": "keep-blobs", "enabled": true, "prefix": "bureau-blobs/", "condition": {"type": "Age", "maxAgeSeconds": 2505600}}
]'
```

It protects each file for 29 days from its upload. After that someone who took over docker-server could delete it; an
`Indefinite` condition would stop that too, but then nothing deleted in Bureau would ever leave the bucket (it couldn't
be read: its key goes with the note).

### 3. An API token for that bucket only

Dashboard: **R2 Object Storage → Manage API tokens → Create API token**:

- Permissions: **Object Read & Write**
- Specify bucket(s): **Apply to specific buckets only → `bureau-backups`**
- TTL: forever (or set a reminder to rotate)

Copy the **Access Key ID** and **Secret Access Key** (shown once) straight into 1Password, item
"Bureau R2 backup token". Note the account's S3 endpoint shown on the same page:
`https://<account-id>.r2.cloudflarestorage.com`.

The token can't list or create buckets; the sidecar never tries.

### 4. The age key pair

On the Mac (`brew install age`):

```sh
age-keygen -pq=false -o bureau-backup.key   # classic key: the sidecar's age 1.2 can't use post-quantum ones
```

Put the whole file's contents (the `AGE-SECRET-KEY-1...` line) into 1Password, item
"Bureau backup age key", field "private key"; then `rm -P bureau-backup.key`. Only the public key
(`age1...`) goes to the server. Without the private key the backups can't be read, so keep it in
1Password (and its emergency kit) only.

### 5. The sidecar's settings on docker-server

Write `/opt/bureau/secrets/backup.env` (mode 600, owned by root; only Compose reads it) without the values passing through a
file on the Mac, for example:

```sh
ssh docker-server 'umask 077; cat > /opt/bureau/secrets/backup.env && chown 0:0 /opt/bureau/secrets/backup.env' <<'ENV'
BACKUP_AGE_RECIPIENT=age1...the public key...
BACKUP_S3_ENDPOINT=https://<account-id>.r2.cloudflarestorage.com
BACKUP_S3_BUCKET=bureau-backups
BACKUP_S3_ACCESS_KEY_ID=<access key id>
BACKUP_S3_SECRET_ACCESS_KEY=<secret access key>
ENV
```

Optional settings, with their defaults: `BACKUP_S3_PREFIX=bureau/`, `BACKUP_S3_REGION=auto`,
`BACKUP_S3_PROVIDER=Cloudflare` (rclone's provider name; `Minio` or `Other` for other stores),
`BACKUP_INTERVAL_SECONDS=3600`, `BACKUP_RETENTION_DAYS=30`, `BACKUP_BLOBS_PREFIX=bureau-blobs/`. Every
backup's images stay restorable for a retention of up to 80 days. The server remembers for 120 days what it deleted
(`removedBlobDays`), so with a longer one, raise that too, or files stay in the bucket for good. `BACKUP_AGE_RECIPIENT` may hold several
public keys separated by spaces, for a second key kept elsewhere.

### 6. Deploy and take the first backup

```sh
scripts/deploy.sh up            # builds bureau-backup:prod as well and starts the sidecar
scripts/deploy.sh backup-now    # one backup now; prints "uploaded bureau-....tar.age: N bytes ..."
scripts/deploy.sh logs          # the sidecar logs each hourly run
```

### An existing /opt/bureau: taking the secrets away from the server's user

Before 2026-12-22 the server's container could read everything in `/opt/bureau/secrets`, the tunnel's token and the
backup settings included. The next `scripts/deploy.sh up` fixes it: it mounts only `server.key` and
`devices.json`, and changes the owners. By hand, the same is:

```sh
cd /opt/bureau
chown 0:0 secrets secrets/* && chmod 711 secrets && chmod 600 secrets/*
chown 10001:10001 secrets/server.key secrets/devices.json
docker compose up -d --force-recreate       # with the new docker-compose.yml
docker exec bureau-server ls /secrets       # devices.json and server.key, nothing else
```

Nobody has checked whether either was ever read. To be sure, make a new R2 token and refresh the tunnel's token.

## The monthly restore drill

```sh
op read 'op://Private/Bureau backup age key/private key' | scripts/restore-drill.sh --env-file <(op inject -i backup.env.tpl)
# or
AGE_IDENTITY_FILE=/path/to/key scripts/restore-drill.sh     # with the BACKUP_S3_* variables in the environment
```

The bucket settings are the same `BACKUP_S3_*` variables as the sidecar's (`BACKUP_AGE_RECIPIENT`
isn't needed), and `BACKUP_BLOBS_PREFIX` if you changed it; `--env-file` reads only those lines. A read-only R2 token for the drill is
better than reusing the sidecar's. With 1Password, a template such as `backup.env.tpl` containing
`BACKUP_S3_SECRET_ACCESS_KEY={{ op://Private/Bureau R2 backup token/secret access key }}` keeps the
values out of files.

The drill, all on docker-server:

1. builds `bureau-backup:drill` and, in it, downloads the newest backup, decrypts it with the key it
   got over ssh's stdin (held only in the container's tmpfs) and checks its integrity. It checks that the bucket
   has every image and file the database names, at the right size, then downloads 20 at random (`DRILL_BLOBS=100`, or
   `all`; mind docker-server's disk) and checks each one's hash;
2. starts `bureau-drill` (`scripts/testenv.sh`, port 2381, `/opt/bureau-drill`) on the restored database;
3. mints a token for the device `drill` with `BureauServer admin new-token`, pulls every record through
   the sealed API (`RestoreDrillTests.swift`), compares the counts by type with the manifest, and opens the images it
   fetched with the keys in the restored database;
4. prints `restore drill: PASS` or `FAIL` with the backup's name, age and counts, and always removes
   the drill server, its images, `/opt/bureau-drill` and the restored data.

Run it on the first of each month; a backup older than about an hour in the summary means the sidecar
has stopped uploading (check `scripts/deploy.sh logs`).

## Restoring for real

1. Stop the server: `docker stop bureau-server`. Keep what's in `/opt/bureau/data` until everything is back.
2. Put the backup's `bureau.sqlite` in `/opt/bureau/data`, and remove `bureau.sqlite-wal` and `-shm`.
3. Put back the images and files: `rclone copy store:bureau-backups/bureau-blobs /opt/bureau/data/blobs`, with the
   settings in `deploy/backup/backup.sh`. Files already there are kept. Everything in `data` belongs to `10001:10001`.
4. Say that it was restored, once, before the server starts and any device reaches it. From `/opt/bureau`:

   ```sh
   docker compose run --rm server admin restored
   ```

   A backup that's marked as a copy needs no telling, and this changes nothing more for it; one from before backups were
   marked, or a copy made another way, does. `backup.sh restore` and the drill say which it is.
5. Start the server. It matches its records to the files within minutes.
6. Open Bureau on each device. Each notices that it has seen more than the server, fetches everything again and sends
   back what the server lost, images and files included. Two devices that send the same thing make one of it, whatever is
   newer stays, and what was deleted stays deleted.

Bureau 0.2.0 and older can't send anything back. A device running it stops with "Update Bureau to keep syncing" and keeps
everything it has. Update it and it does the rest. Don't disconnect it before that: 0.2.0 may say that everything is on the
server. One connected since the restore goes on, and agents only start again.

A device on 0.6 or older doesn't know an area's blog, the marks on its posts or the areas chosen in Settings, and doesn't send
those back. Open Bureau on an updated device first.

Handwritten pages come in again from the tablet's folder, if there is one, without making any twice. The folder itself isn't
in Bureau's backups: the notes, pictures and transcripts made from it are.

What doesn't come back by itself:

- devices and agents' keys made since the backup: connect those again. One revoked since then works again, so revoke it
  again (`BureauServer admin devices`, `admin agents`);
- the versions of a note between the backup's and the newest one, and what was still waiting for review. What a device
  sends back counts as written on that device;
- what only an agent had. Agents keep nothing.

If step 4 was forgotten, the server finds out from the first device with the whole library that has seen more than it
has. Until then changes may be made under numbers that device already knows, so some may have to be put right by hand.
Notes changed on both sides are kept as "Changed in two places", and lines deleted since the backup may be back.

## Images from GHCR

`.github/workflows/server-image.yml` builds `ghcr.io/stephenmhoc/bureau-server` and
`ghcr.io/stephenmhoc/bureau-backup` for linux/amd64 on each `v*` tag except the Mac's `v*-mac` (and on demand), tagged with the
version, the short commit and `latest`. To deploy a release instead of building on the host:

```sh
git tag v1.2.3 && git push origin v1.2.3     # wait for the workflow
scripts/deploy.sh up --tag v1.2.3            # or BUREAU_IMAGE_TAG=v1.2.3 scripts/deploy.sh up
```

docker-server must be able to pull them. Either make both packages public (GitHub → your profile →
Packages → the package → Package settings → Change visibility; the images hold no secrets), or keep
them private and log the host in once with a classic personal access token that has only
`read:packages`:

```sh
ssh docker-server 'docker login ghcr.io -u stephenmhoc --password-stdin' <<< "$(op read 'op://Private/GHCR read token/credential')"
```
