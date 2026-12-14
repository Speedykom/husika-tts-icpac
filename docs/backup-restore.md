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
- If the uploads copy fails, the DB backup is kept, the script exits non-zero
  and nothing is pruned that night. That way the last good snapshot is never
  deleted.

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

### Requirements

`rsync` must be installed on the host (`apt-get install rsync`). `python3`
is used by `restore.sh` to validate the DB and check audio files, and is
present on standard Ubuntu/Debian images.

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
   become healthy.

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

### Older backups without uploads

Backups taken before uploads were backed up have no `uploads_<TS>/`. For
those, only the DB is restored and `data/uploads/` is left unchanged. The
missing-audio report shows which ratings then point at files that don't exist.

### Undo a restore

Restore the safety copy the same way. Its uploads come back with it:

```bash
sudo /srv/husika/scripts/restore.sh /srv/husika/backups/pre-restore_20261212_101500/husika.db
```

### If a restore was interrupted

If the server died (or the script was killed with `kill -9`) during a restore,
you may find `data/uploads.pre-restore/`.
That folder is the uploads from before the restore. `restore.sh` refuses to run while it exists.
Move it back to `data/uploads/` (or delete it if `data/uploads/` is
correct), then run the restore again.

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

The uploads backup runs inside `backup.sh`, so this cron line did not change.
An existing install only needs `rsync`, which older servers may not have:

```bash
sudo apt-get install -y rsync
```

Without it, the nightly DB backup still runs and old backups are still
pruned, but each run logs an error and saves no uploads snapshot. Settings
such as `BACKUP_KEEP_DAYS`,
`CONTAINER` and `DB_PATH` are read from `/srv/husika/.env` on every run, so
changing them needs no reinstall either.

**If the cron line itself changes** (the schedule, the script path, the log
path or a variable set on it), re-run the installer on the server, as root,
after deploying the new script. `/etc/cron.d/husika-backup` is only written
by the installer:

```bash
sudo /srv/husika/scripts/install-cron.sh
cat /etc/cron.d/husika-backup   # confirm the new line
```

Logs go to `/var/log/husika-backup.log`.
