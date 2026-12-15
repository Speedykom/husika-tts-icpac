# Backup and restore

The VPS stack in `/srv/husika` keeps two kinds of data under `./data`, which
is mounted into the app container at `/app/data`:

- `data/husika.db`: the SQLite database (users, ratings, logs).
- `data/uploads/`: audio files from `POST /upload-audio`. A rating points at
  its file through `ratings.audio_file` (`uploads/<name>`).

A rating's audio is only usable when both are restored from the same point
in time. The scripts in `scripts/` handle that.

## What the nightly backup does

`scripts/backup.sh` runs from cron at 02:00 and writes to `/srv/husika/backups/`:

```
backups/
  husika_20261211_020001.db      # DB copy (SQLite backup API, safe while running)
  uploads_20261211_020001/       # data/uploads at the same run
  husika_20261212_020001.db
  uploads_20261212_020001/
  pre-restore_20261212_101500/   # created by restore.sh, see below
```

- The DB file and the uploads folder of one run share a timestamp. That shared
  timestamp is how `restore.sh` pairs them.
- The DB is copied first, then the uploads. A rating references a file only
  after the upload has finished, so every `audio_file` in the DB backup
  is already on disk when the uploads are copied.
- Uploads are copied with `rsync --link-dest` against the previous snapshot.
  Files that haven't changed are hard links, so a night with no new uploads
  takes almost no space. Each folder is still a complete copy that can be
  browsed, copied off the server or deleted on its own.
- A snapshot is written to `uploads_<TS>.partial/` and renamed only when
  complete. A `.partial` left by a crashed run is removed on the next run.
- If the uploads copy fails, the DB backup is kept and the script exits
  non-zero. Old backups are still pruned, but the newest snapshot and its DB
  are always kept (see Retention), so the last good snapshot is never deleted.
- Only one run at a time: a run waits (up to an hour) for an earlier one to
  finish, using `flock` on `backups/.backup.lock`.
- The run is then copied off the server and a health check is pinged. See
  [Off-server copies and alerts](#off-server-copies-and-alerts).

### Retention

`BACKUP_KEEP_DAYS` in `/srv/husika/.env` (default 7) applies to:

- `husika_*.db` and `uploads_*/`, which are removed together. The newest
  `uploads_*/` and its `husika_*.db` are always kept, however old, so a run of
  failed uploads snapshots never prunes away the last complete pair.
- `pre-restore_*/` folders. The newest one is always kept, however old, so
  the last restore can still be undone.

Pruning runs even when the uploads snapshot fails (for example, if `rsync` is
missing): the DB backup is still saved, the run exits with an error, and the
disk does not fill up with DB backups that are never deleted.

While the off-server copy fails, local DB backups and snapshots are kept
longer, up to `BACKUP_MAX_KEEP_DAYS` (default 30), so they are not deleted
before they have left the server. Past that hard limit they are deleted
anyway so the disk can't fill, and the alert says so.

Off-server copies have their own retention, `OFFSITE_KEEP_DAYS` (see below).

### Requirements

`rsync`, `rclone` and `curl` must be installed on the host
(`apt-get install rsync rclone curl`). `python3` is used by `restore.sh` to
validate the DB and check audio files, and is present on standard
Ubuntu/Debian images.

## Off-server copies and alerts

A backup that only lives on the server is lost with the server. After each
local backup, `backup.sh` copies the run off the server with
[rclone](https://rclone.org) and reports the result to a dead-man's-switch
health check.

### What gets copied

`OFFSITE_REMOTE` (in `.env`) names an rclone remote and path, e.g.
`husika-minio:husika-backups/prod`. Under it:

```
db/husika_20261211_020001.db          # the night's DB backup
manifests/uploads_20261211_020001.txt # the files in that night's uploads snapshot
uploads/audio_....wav                 # one shared folder of upload files
```

Uploads are write-once, so they are stored once in `uploads/`. Each night's
manifest records which files that night's snapshot had, so any night can be
rebuilt exactly without storing a full copy of the uploads every night. The
DB file is uploaded last: a `db/` entry only appears once its uploads are
there. rclone verifies each file's checksum after upload.

- **Provider is configuration.** The endpoint and keys live only in the rclone
  config file (`RCLONE_CONFIG`, default `/root/.config/rclone/rclone.conf`,
  root-only). It works with MinIO or any other S3-compatible store (Garage,
  Ceph RGW, SeaweedFS, ...); to switch, edit that file and `OFFSITE_REMOTE`.
  Inline `:backend,key=...:` remotes are refused because they would put keys
  on the command line and in the log.
- **Retention.** `OFFSITE_KEEP_DAYS` (default 30) prunes `db/` and
  `manifests/` by age after each successful run. It must be at least
  `BACKUP_KEEP_DAYS`; otherwise every run fails with an error saying so. The
  `uploads/` pool is not pruned: kept DB backups point into it, and it only
  grows by what `data/uploads/` grows.
- **Failures.** If the copy fails (or the config is missing or wrong), the
  local backup is kept, nothing is pruned off the server, the run exits
  non-zero and an alert is sent. Local backups are kept up to
  `BACKUP_MAX_KEEP_DAYS` (default 30) instead of `BACKUP_KEEP_DAYS`, so they
  are not deleted before they have left the server unless the copy has been
  failing for that long. If only the uploads snapshot failed, the DB is still
  copied off the server.

### Alerts (dead-man's switch)

`HEALTHCHECK_URL` (in `.env`) is a [Healthchecks](https://healthchecks.io)
ping URL, either hosted or self-hosted. Each run pings:

| When | URL | Effect |
| --- | --- | --- |
| start | `<url>/start` | starts the run timer |
| success | `<url>` | check is up |
| any failure | `<url>/fail` | alert now |
| no success within period + grace | (nothing) | alert: the run never happened or hung |

The last row is why this is a dead-man's switch: cron not running, the
server being down or the script hanging all alert, because the checker
notices the missing ping. Healthchecks forwards alerts to email, Slack,
Teams, Matrix and others; set that up in its UI.

The ping body is a fixed status line, e.g.
`husika backup FAILED (exit 1, step: offsite-upload) on <host>. See /var/log/husika-backup.log.`
It never contains paths, remote names, URLs, keys or log lines. The ping
URL is handed to curl on stdin, so it is not visible in `ps` and never
written to the log. A failed ping is logged as a warning but does not fail
the backup.

If `HEALTHCHECK_URL` is empty, backups still run and each run logs a
warning that alerts are off.

## One-time server setup

CI ships only the Docker image, so scripts and config reach `/srv/husika`
by hand. Do this once, as root, after merging HT-81.

**1. Prepare the bucket** (on the MinIO side, with an admin alias in `mc`).
Use a dedicated user that can only reach this bucket, and turn on
versioning. Then a deleted or overwritten object stays recoverable for 14
days, even if the backup server's key is misused:

```bash
mc mb minio-admin/husika-backups
mc version enable minio-admin/husika-backups
mc ilm rule add --noncurrent-expire-days 14 minio-admin/husika-backups
cat > husika-backup-policy.json <<'EOF'
{"Version": "2012-10-17", "Statement": [
  {"Effect": "Allow", "Action": ["s3:ListBucket", "s3:GetBucketLocation"],
   "Resource": ["arn:aws:s3:::husika-backups"]},
  {"Effect": "Allow", "Action": ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"],
   "Resource": ["arn:aws:s3:::husika-backups/*"]}]}
EOF
mc admin user add minio-admin husika-backup '<generated secret>'
mc admin policy create minio-admin husika-backup husika-backup-policy.json
mc admin policy attach minio-admin husika-backup --user husika-backup
```

**2. Create the health check.** In Healthchecks, add a check with period
**1 day** and grace **2 hours**, schedule 02:00 (server time). Add the team
channel as its integration and copy its ping URL.

**3. On the server**, install the tools and write the rclone config (root
only):

```bash
sudo apt-get install -y rclone curl rsync logrotate
sudo install -d -m 700 /root/.config/rclone
sudo tee /root/.config/rclone/rclone.conf >/dev/null <<'EOF'
[husika-minio]
type = s3
provider = Minio
endpoint = https://minio.example.org
access_key_id = husika-backup
secret_access_key = <generated secret>
region = us-east-1
no_check_bucket = true
EOF
sudo chmod 600 /root/.config/rclone/rclone.conf
sudo rclone lsd husika-minio:husika-backups   # must list without error
```

**4. Copy the scripts** from a checkout of `main`:

```bash
scp scripts/backup.sh scripts/restore.sh scripts/offsite_lib.sh \
    scripts/check_uploads.py scripts/install-cron.sh scripts/husika-backup.logrotate \
    <user>@<server>:/tmp/
ssh <user>@<server> 'sudo install -m 755 /tmp/backup.sh /tmp/restore.sh /tmp/install-cron.sh /srv/husika/scripts/ &&
  sudo install -m 644 /tmp/offsite_lib.sh /tmp/check_uploads.py /tmp/husika-backup.logrotate /srv/husika/scripts/'
```

**5. Add the settings** to `/srv/husika/.env` (see `.env.production.example`):

```
OFFSITE_REMOTE=husika-minio:husika-backups/prod
OFFSITE_KEEP_DAYS=30
RCLONE_CONFIG=/root/.config/rclone/rclone.conf
HEALTHCHECK_URL=https://hc-ping.com/<uuid>
```

`.env` should already be `chmod 600`; the ping URL is a secret too.

**6. Re-run the installer** once. The cron line is unchanged, but this
installs `/etc/logrotate.d/husika-backup` and warns about anything missing:

```bash
sudo /srv/husika/scripts/install-cron.sh
```

**7. Run a backup by hand** and check all three places:

```bash
sudo DEPLOY_DIR=/srv/husika /srv/husika/scripts/backup.sh
sudo rclone lsf husika-minio:husika-backups/prod/db   # the new husika_<TS>.db
```

The Healthchecks check should show a start and a success ping.

**8. Do a test restore** from the off-server copy:
[offsite-restore-test.md](offsite-restore-test.md).

### Run a backup by hand

```bash
sudo DEPLOY_DIR=/srv/husika /srv/husika/scripts/backup.sh
```

## Restore

List the backups. Those marked `+uploads` have an uploads snapshot:

```bash
sudo /srv/husika/scripts/restore.sh
```

Restore one:

```bash
sudo /srv/husika/scripts/restore.sh /srv/husika/backups/husika_20261211_020001.db
```

Before any downtime, the script:

1. Validates the DB file (SQLite header and `PRAGMA integrity_check`).
2. Finds the matching `uploads_<TS>/`, if there is one.
3. Lists every rating whose audio file would be missing after the restore.
   This is a warning only: you have 5 seconds to cancel with Ctrl+C.

It then stops the stack (the site returns 502 during the restore) and:

1. Saves the current DB and the current `data/uploads/` to
   `backups/pre-restore_<TS>/` (`husika.db` and `uploads/`). The copy is
   written to `pre-restore_<TS>.partial/` and renamed only once complete.
2. Copies the backup DB and uploads snapshot next to the live ones
   (`husika.db.restore-tmp`, `uploads.restore-tmp/`).
3. Swaps them in by renaming, then starts the stack and waits for the app to
   become healthy. Just before the DB swap, the live DB's `husika.db-wal` and
   `husika.db-shm` (present only after an unclean shutdown) are renamed to
   `*.restore-old`, so the old WAL is never replayed onto the restored DB. If
   the swap fails they are put back, so writes not yet in the DB file are
   kept. Once it succeeds they are deleted; the safety copy still has them.

If any copy or rename fails (for example, a full disk), or the restore is
interrupted (Ctrl+C, a dropped SSH session, `kill`), the restore aborts. Any
partial swap is undone, the live DB and uploads are left as they were, and
the stack is started again on them. If the interruption comes after the
restored DB was swapped in, the restore is kept and the stack is started.
When the SSH session drops, there is no terminal left to report to, so the
rest of the output (what was rolled back or kept) goes to
`/srv/husika/restore-interrupted.log`. Read it after reconnecting.

If putting the live uploads back fails, the script says so, leaves the stack
down and tells you where the uploads are (`data/uploads.pre-restore/`), so
the app never runs without them.

### Restore from the off-server copy

Use this when the local backups are gone or damaged (for example, a new
server). It needs rclone and the same `.env` settings and rclone config as
above. List the off-server backups:

```bash
sudo /srv/husika/scripts/restore.sh --from-offsite
```

Fetch and check one without touching anything live, with no downtime:

```bash
sudo /srv/husika/scripts/restore.sh --dry-run --from-offsite husika_20261211_020001.db
```

This downloads the DB and rebuilds its uploads snapshot from the manifest
into `backups/offsite-restore_<TS>/`, checks that every listed file arrived,
validates the DB and reports ratings with missing audio. Exit 0 means it is
usable, 2 means it is usable but some ratings would have no audio, and 1
means it can't be used. Drop `--dry-run` to restore it; from then on it is a
normal restore (safety copy, swap, health wait). `offsite-restore_*` folders
are pruned with the local backups after `BACKUP_KEEP_DAYS`.

`--dry-run` also works on a local backup file, and may come before or after
the backup name.

### Older backups without uploads

Backups taken before uploads were backed up have no `uploads_<TS>/`. For
those, only the DB is restored and `data/uploads/` is left unchanged. The
missing-audio report shows which ratings then point at files that don't exist.

### Undo a restore

Restore the safety copy the same way. Its uploads come back with it:

```bash
sudo /srv/husika/scripts/restore.sh /srv/husika/backups/pre-restore_20261212_101500/husika.db
```

If the safety copy also has `husika.db-wal` (the live DB had writes that were
not yet in its main file, e.g. after an unclean shutdown), `restore.sh` merges
it into the copy it restores, so those writes come back too. Keep the `-wal`
next to `husika.db` in that folder; restoring only the `.db` would lose them.
If the merge fails, the restore stops before any downtime.

### If a restore was interrupted

If the server died (or the script was killed with `kill -9`) during a restore,
you may find `data/uploads.pre-restore/`.
That folder is the uploads from before the restore. `restore.sh` refuses to run while it exists.
Move it back to `data/uploads/` (or delete it if `data/uploads/` is
correct), then run the restore again.

The same applies to `data/husika.db-wal.restore-old` and
`data/husika.db-shm.restore-old`: the live DB's WAL files from before the
restore, which may hold recent writes. If `data/husika.db` is still the
database from before the restore, rename them back (drop `.restore-old`)
before starting the stack. If the restore went through, delete them.

## Check that ratings and audio files match

Run this at any time, for example after a restore or before copying backups
off the server:

```bash
python3 /srv/husika/scripts/check_uploads.py /srv/husika/data/husika.db
# or check a backup pair:
python3 /srv/husika/scripts/check_uploads.py backups/husika_<TS>.db <dir containing uploads/>
```

It exits 0 if every `ratings.audio_file` exists, 1 if any are missing (each is
listed with reviewer, language and phrase), and 2 if the DB can't be read. A
path that points outside `uploads/` (absolute, or with `..`) counts as
missing. It opens the DB read-only and leaves no files behind, even next to a
backup with a leftover `-wal`.

## Cron

`scripts/install-cron.sh` writes `/etc/cron.d/husika-backup`:

```
0 2 * * * root DEPLOY_DIR=/srv/husika /srv/husika/scripts/backup.sh >> /var/log/husika-backup.log 2>&1
```

The uploads backup and the off-server copy run inside `backup.sh`, so this
cron line has not changed. An existing install only needs the new tools,
which older servers may not have:

```bash
sudo apt-get install -y rsync rclone curl
```

Without `rsync`, the nightly DB backup still runs and old backups are still
pruned, but each run logs an error and saves no uploads snapshot. Settings
such as `BACKUP_KEEP_DAYS`, `BACKUP_MAX_KEEP_DAYS`, `CONTAINER`, `DB_PATH`,
`OFFSITE_*`, `RCLONE_CONFIG` and `HEALTHCHECK_URL` are read from
`/srv/husika/.env` on every run, so changing them needs no reinstall. None of
them is put on the cron line.

**If the cron line itself changes** (the schedule, the script path, the log
path or a variable set on it), re-run the installer on the server, as root,
after deploying the new script. `/etc/cron.d/husika-backup` is only written
by the installer:

```bash
sudo /srv/husika/scripts/install-cron.sh
cat /etc/cron.d/husika-backup   # confirm the new line
```

Logs go to `/var/log/husika-backup.log` (mode 640, root). The installer also
writes `/etc/logrotate.d/husika-backup`, which rotates it weekly and keeps 12
compressed weeks. The log contains backup paths and the remote name, never
credentials or the ping URL.
