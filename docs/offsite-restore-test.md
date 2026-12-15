# Runbook: test restore from the off-server copy

Run this once after the off-server setup in
[backup-restore.md](backup-restore.md#one-time-server-setup), and again after
any change to the bucket, the rclone config or the backup scripts. It proves
that a backup can be rebuilt from the bucket alone, and that a failure
really alerts. It takes about 30 minutes. Production is not touched: part A
has no downtime, and part B runs on a separate machine.

Record the results at the end in the ticket.

## Before you start

- The one-time setup is done, and at least one nightly run has succeeded
  (the Healthchecks check is green).
- You have root on the production server.
- For part B: a scratch machine with Docker (a staging VM or a laptop), and
  the same app image tag as production.

## A. Fetch and verify on the production server (no downtime)

1. List the off-server backups and pick the newest one marked `+uploads`:

   ```bash
   sudo /srv/husika/scripts/restore.sh --from-offsite
   ```

2. Fetch it and check it, without touching anything live:

   ```bash
   sudo /srv/husika/scripts/restore.sh --dry-run --from-offsite husika_<TS>.db
   echo "exit: $?"
   ```

   Expect:
   - `Downloading N upload file(s)` with no `missing off the server` lines.
   - `passed SQLite validation`.
   - `OK: all N rating audio files` from the audio check.
   - `exit: 0`. An exit of 2 means some ratings have no audio file; note
     which ones. An exit of 1 means the test failed: stop and investigate.

3. Compare the download with the local backup of the same night, if it still
   exists:

   ```bash
   cd /srv/husika/backups
   cmp husika_<TS>.db offsite-restore_*/husika_<TS>.db && echo "DB identical"
   diff -r uploads_<TS> offsite-restore_*/uploads_<TS> && echo "uploads identical"
   ```

4. Clean up (it would also be pruned after `BACKUP_KEEP_DAYS`):

   ```bash
   sudo rm -rf /srv/husika/backups/offsite-restore_*
   ```

## B. Full restore on a scratch machine

This proves that the server can be rebuilt from the bucket alone.

1. On the scratch machine, create a deploy dir with the production
   `docker-compose.yml`, the scripts, and a `.env` copied from production with
   its public-facing settings (domain, Caddy) adjusted. Then add the rclone
   config:

   ```bash
   sudo mkdir -p /srv/husika/scripts /srv/husika/data /srv/husika/backups
   # copy docker-compose.yml, .env and scripts/* (as in the one-time setup)
   sudo install -d -m 700 /root/.config/rclone
   sudo install -m 600 rclone.conf /root/.config/rclone/rclone.conf   # same as production
   sudo apt-get install -y rclone rsync
   ```

2. Start the stack once so the app creates an empty DB, then restore over it:

   ```bash
   cd /srv/husika && sudo docker compose up -d
   sudo /srv/husika/scripts/restore.sh --from-offsite husika_<TS>.db
   ```

   Expect `Restore complete`. The script waits until the app's health check
   passes.

3. Check the data:
   - The ratings count matches production at `<TS>`:

     ```bash
     python3 -c "import sqlite3; print(sqlite3.connect('/srv/husika/data/husika.db').execute('select count(*) from ratings').fetchone()[0])"
     ```

   - In the UI, open a few ratings that have recordings and play them.
   - `python3 /srv/husika/scripts/check_uploads.py /srv/husika/data/husika.db`
     exits 0.

4. Tear down. The scratch machine holds production data and the backup key:

   ```bash
   cd /srv/husika && sudo docker compose down -v
   sudo rm -rf /srv/husika /root/.config/rclone/rclone.conf
   ```

## C. Check that alerts fire

1. **Failure alert.** On the production server, point one run at a remote that
   doesn't exist. Values set in the environment override `.env`, so nothing
   is edited:

   ```bash
   sudo OFFSITE_REMOTE=nonexistent:bucket DEPLOY_DIR=/srv/husika /srv/husika/scripts/backup.sh
   echo "exit: $?"
   ```

   Expect `exit: 1`, the message `rclone remote 'nonexistent' is not defined`,
   and within a minute a Healthchecks alert in the team channel whose body
   names `step: offsite-upload`. The local backup from this run is kept.
   Then run a normal backup so the check goes green again:

   ```bash
   sudo DEPLOY_DIR=/srv/husika /srv/husika/scripts/backup.sh
   ```

2. **Missed-run alert.** Don't stop cron for this. In Healthchecks, confirm
   the check's period (1 day) and grace (2 hours). Then use
   **Send test notification** on the integration to confirm the channel
   receives it.

## Record

| Item | Result |
| --- | --- |
| Date, operator | |
| Backup tested (`husika_<TS>.db`) | |
| A: dry-run exit code, upload files fetched | |
| A: identical to the local copy (DB / uploads) | |
| B: restore complete, ratings count, audio plays | |
| C: failure alert received (time) | |
| C: test notification received | |
| Follow-ups | |
