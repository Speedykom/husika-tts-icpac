#!/bin/bash
set -euo pipefail

DEPLOY_DIR=${DEPLOY_DIR:-/srv/husika}

ENV_FILE=$DEPLOY_DIR/.env

# Read one KEY=value from the deploy .env without executing it. The file is in
# docker compose's format, not shell: JSON model maps or secrets containing
# spaces, quotes or `$` would break (or run) under `source`, and with `set -e`
# that would silently stop the nightly backup.
env_value() {
  [ -f "$ENV_FILE" ] || return 0
  sed -n "s/^[[:space:]]*$1=//p" "$ENV_FILE" | tail -n 1 |
    sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}

# Precedence: variable already set in the environment > deploy .env > default.
CONTAINER=${CONTAINER:-$(env_value CONTAINER)}
CONTAINER=${CONTAINER:-husika-app-1}
# In-container DB path, matching docker-compose.yml's DB_PATH.
DB_PATH=${DB_PATH:-$(env_value DB_PATH)}
DB_PATH=${DB_PATH:-/app/data/husika.db}
KEEP_DAYS=${BACKUP_KEEP_DAYS:-$(env_value BACKUP_KEEP_DAYS)}
KEEP_DAYS=${KEEP_DAYS:-7}
# While the off-server copy keeps failing (or OFFSITE_REMOTE isn't set yet),
# local backups are kept past KEEP_DAYS so nothing is deleted before it has
# left the server, but only up to this hard limit, so the disk can't fill.
MAX_KEEP_DAYS=${BACKUP_MAX_KEEP_DAYS:-$(env_value BACKUP_MAX_KEEP_DAYS)}
MAX_KEEP_DAYS=${MAX_KEEP_DAYS:-30}
# How long a run waits for an earlier one still running (seconds).
LOCK_WAIT=${BACKUP_LOCK_WAIT:-3600}
# Dead-man's switch (healthchecks.io-style ping URL, hosted or self-hosted).
# Every run pings <url>/start, then <url> on success or <url>/fail on failure;
# a run that never pings success (cron, host or script down) alerts from the
# checker's side once the check's period + grace time pass.
HEALTHCHECK_URL=${HEALTHCHECK_URL:-$(env_value HEALTHCHECK_URL)}

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=scripts/offsite_lib.sh
. "$SCRIPT_DIR/offsite_lib.sh"
offsite_load_config

# Host-side paths. ./data is bind-mounted to the container's data dir, so the
# live DB and the temp copy the container writes both appear under ./data.
DB_NAME=$(basename "$DB_PATH")
DATA_DIR=$DEPLOY_DIR/data
BACKUP_DIR=$DEPLOY_DIR/backups
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
BACKUP_FILE=$BACKUP_DIR/husika_$TIMESTAMP.db
TMP_DB=$DATA_DIR/backup_tmp.db
HOST_DB_PATH=$DATA_DIR/$DB_NAME
CONTAINER_TMP_DB=$(dirname "$DB_PATH")/backup_tmp.db
# /upload-audio writes to /app/data/uploads, i.e. ./data/uploads on the host.
# The uploads snapshot shares this run's timestamp so it pairs with the DB backup.
UPLOADS_DIR=$DATA_DIR/uploads
UPLOADS_SNAPSHOT=$BACKUP_DIR/uploads_$TIMESTAMP
UPLOADS_PARTIAL=$UPLOADS_SNAPSHOT.partial

MANIFEST=""

# hc_ping <suffix> <message>: ping HEALTHCHECK_URL<suffix> with a short body.
# The URL is passed to curl on stdin (-K -), so it is never on a command line
# that ps shows, and curl's own errors are dropped so it never reaches the log.
# The body is a fixed status line: no paths, URLs, keys or log excerpts. A
# failed ping is logged but never fails the backup itself.
hc_ping() {
  [ -n "$HEALTHCHECK_URL" ] || return 0
  if ! printf 'url = "%s"\n' "${HEALTHCHECK_URL%/}$1" |
    curl -fsS -m 10 --retry 3 -o /dev/null -K - --data-raw "$2" 2>/dev/null; then
    echo "[$(date)] WARNING: health check ping${1:+ ($1)} failed; check HEALTHCHECK_URL and the network."
  fi
}

# Steps that failed in this run, for the alert body.
FAILED=""
STEP=db-backup
on_exit() {
  local rc=$?
  # Ensure a stale temp copy is never left behind if the backup fails partway.
  rm -f "$TMP_DB"
  rm -rf "$UPLOADS_PARTIAL"
  [ -z "$MANIFEST" ] || rm -f "$MANIFEST"
  if [ "$rc" = 0 ]; then
    hc_ping "" "husika backup OK on $(hostname)"
  else
    local note=""
    case ,$FAILED, in
      *,offsite-upload,*) note=" Local backups are kept for at most $MAX_KEEP_DAYS days until the off-server copy works again." ;;
    esac
    hc_ping /fail "husika backup FAILED (exit $rc, step: ${FAILED:-$STEP}) on $(hostname).$note See /var/log/husika-backup.log."
  fi
}
trap on_exit EXIT

if [ -z "$HEALTHCHECK_URL" ]; then
  echo "[$(date)] WARNING: HEALTHCHECK_URL is not set; failed or missed backups will not alert."
fi
hc_ping /start "husika backup started on $(hostname)"

mkdir -p "$BACKUP_DIR"

# One run at a time: two overlapping runs (e.g. a manual "test it now" run and
# the nightly cron) would delete each other's uploads_*.partial. Wait for the
# other run rather than fail, so both still back up.
if command -v flock >/dev/null 2>&1; then
  exec 9>"$BACKUP_DIR/.backup.lock"
  if ! flock -w "$LOCK_WAIT" 9; then
    echo "[$(date)] ERROR: another backup.sh run still holds $BACKUP_DIR/.backup.lock after ${LOCK_WAIT}s."
    FAILED=locked
    exit 1
  fi
else
  echo "[$(date)] WARNING: flock is not installed; overlapping runs are not prevented."
fi

case $MAX_KEEP_DAYS in
  '' | *[!0-9]*)
    echo "[$(date)] WARNING: BACKUP_MAX_KEEP_DAYS must be a whole number of days, got '$MAX_KEEP_DAYS'; using 30."
    MAX_KEEP_DAYS=30
    ;;
esac
[ "$MAX_KEEP_DAYS" -ge "$KEEP_DAYS" ] || MAX_KEEP_DAYS=$KEEP_DAYS

if [ ! -f "$HOST_DB_PATH" ]; then
  echo "ERROR: database not found at $HOST_DB_PATH"
  exit 1
fi

# Use SQLite backup API for a consistent copy (safe while app is running)
docker exec "$CONTAINER" /app/.venv/bin/python3 -c "
import sqlite3
src = sqlite3.connect('$DB_PATH')
dst = sqlite3.connect('$CONTAINER_TMP_DB')
src.backup(dst)
src.close()
dst.close()
"

mv "$TMP_DB" "$BACKUP_FILE"

echo "[$(date)] Backup saved: $BACKUP_FILE"

# Snapshot data/uploads next to the DB backup. Runs after the DB copy on
# purpose: a rating only points at an upload once that upload has been fully
# written, so every ratings.audio_file in the DB backup is already on disk here.
#
# rsync --link-dest hard-links files that are unchanged since the previous
# snapshot instead of copying them. Uploads are write-once (timestamped names,
# never edited), so a night with no new uploads costs only directory entries,
# yet every snapshot is a complete tree and any of them can be deleted on its
# own. rsync writes into a .partial dir that is only renamed on success, so a
# half-written snapshot is never picked up by restore.sh or as a link target.
snapshot_uploads() {
  if ! command -v rsync >/dev/null 2>&1; then
    echo "ERROR: rsync is not installed (apt-get install rsync)"
    return 1
  fi
  # Leftovers from an earlier run that was killed mid-copy.
  find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name 'uploads_*.partial' \
    -exec rm -rf {} + || return 1

  local prev
  prev=$(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name 'uploads_*' \
    ! -name '*.partial' | sort | tail -n 1)

  mkdir -p "$UPLOADS_PARTIAL" || return 1
  if [ ! -d "$UPLOADS_DIR" ]; then
    # Nothing uploaded yet: an empty snapshot still records that state.
    echo "[$(date)] No uploads dir at $UPLOADS_DIR; saving an empty snapshot"
  elif [ -n "$prev" ]; then
    # --link-dest resolves relative paths against the destination, so pass it
    # absolute (DEPLOY_DIR may be relative when testing locally).
    prev=$(cd "$prev" && pwd) || return 1
    rsync -a --link-dest="$prev" "$UPLOADS_DIR"/ "$UPLOADS_PARTIAL"/ || return 1
  else
    rsync -a "$UPLOADS_DIR"/ "$UPLOADS_PARTIAL"/ || return 1
  fi

  mv "$UPLOADS_PARTIAL" "$UPLOADS_SNAPSHOT" || return 1
  # rsync -a copied the source dir's mtime, which is the time of the last
  # upload and may be weeks old. Give the snapshot its DB backup's mtime so the
  # pair ages, and is pruned, together.
  touch -r "$BACKUP_FILE" "$UPLOADS_SNAPSHOT" || return 1
  echo "[$(date)] Uploads snapshot saved: $UPLOADS_SNAPSHOT"
}

# Copy this run off the server: uploads first (new pool files, then the
# run's manifest), the DB file last, so a db/ entry only appears once
# everything it needs is there. rclone verifies each upload's checksum.
offsite_upload() {
  offsite_check "$KEEP_DAYS" || return 1
  if [ -d "$UPLOADS_SNAPSHOT" ]; then
    MANIFEST=$(mktemp) || return 1
    (cd "$UPLOADS_SNAPSHOT" && find . -type f | sed 's|^\./||' | LC_ALL=C sort) \
      >"$MANIFEST" || return 1
    rclone copy --retries 3 "$UPLOADS_SNAPSHOT" "$OFFSITE_REMOTE/uploads" || return 1
    rclone copyto --retries 3 "$MANIFEST" \
      "$OFFSITE_REMOTE/manifests/uploads_$TIMESTAMP.txt" || return 1
  fi
  rclone copyto --retries 3 "$BACKUP_FILE" \
    "$OFFSITE_REMOTE/db/$(basename "$BACKUP_FILE")" || return 1
  echo "[$(date)] Off-server copy saved: $OFFSITE_REMOTE/db/$(basename "$BACKUP_FILE")"
}

# Prune off-server DB files and manifests by their age (rclone keeps each
# file's original mtime). The uploads pool is not pruned: kept DB files still
# point into it, and it only grows by what data/uploads grows.
offsite_prune() {
  rclone delete --min-age "${OFFSITE_KEEP_DAYS}d" --include 'husika_*.db' \
    "$OFFSITE_REMOTE/db" || return 1
  rclone delete --min-age "${OFFSITE_KEEP_DAYS}d" --include 'uploads_*.txt' \
    "$OFFSITE_REMOTE/manifests" || return 1
  echo "[$(date)] Cleaned up off-server backups older than $OFFSITE_KEEP_DAYS days"
}

STEP=uploads-snapshot
if ! snapshot_uploads; then
  echo "[$(date)] ERROR: uploads snapshot failed. The DB backup $BACKUP_FILE was kept."
  FAILED=uploads-snapshot
fi

# Runs even when the uploads snapshot failed, so the DB still leaves the server.
STEP=offsite-upload
PRUNE_DAYS=$KEEP_DAYS
if ! offsite_upload; then
  echo "[$(date)] ERROR: off-server copy failed. The local backup $BACKUP_FILE was kept."
  FAILED="${FAILED:+$FAILED,}offsite-upload"
  # Keep local backups that may not have left the server, up to the hard limit.
  PRUNE_DAYS=$MAX_KEEP_DAYS
  echo "Local backups are kept for up to $MAX_KEEP_DAYS days (BACKUP_MAX_KEEP_DAYS) while the off-server copy fails;"
  echo "older ones are then deleted even though they may have no off-server copy."
fi

# Local pruning runs even when this run failed: skipping it would add a backup
# every night and delete none until the disk fills. A failed uploads snapshot
# is covered by always keeping the newest snapshot and its DB, however old,
# so a run of failed snapshots never prunes away the last complete pair.
STEP=local-prune
newest_snap=$(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name 'uploads_*' \
  ! -name '*.partial' | sort | tail -n 1)
keep_snap=${newest_snap:+$(basename "$newest_snap")}
keep_db=${keep_snap:+husika_${keep_snap#uploads_}.db}
# Remove DB files and their uploads snapshots older than PRUNE_DAYS. Downloads
# left by restore.sh --from-offsite are always pruned after KEEP_DAYS.
find "$BACKUP_DIR" -name "husika_*.db" ! -path '*/offsite-restore_*' \
  ! -name "${keep_db:-.}" -mtime +"$PRUNE_DAYS" -delete
find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name 'uploads_*' \
  ! -name "${keep_snap:-.}" -mtime +"$PRUNE_DAYS" -exec rm -rf {} +
find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name 'offsite-restore_*' \
  -mtime +"$KEEP_DAYS" -exec rm -rf {} +

# Safety copies made by restore.sh (pre-restore_*) follow the same retention,
# except the newest complete one is always kept, however old, so the last
# restore can still be undone. restore.sh builds each one as
# pre-restore_<TS>.partial and renames it when complete, so an aborted restore
# never leaves a half-written copy that would count as the newest.
newest_safety=$(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d \
  -name 'pre-restore_*' ! -name '*.partial' | sort | tail -n 1)
keep_safety=${newest_safety:+$(basename "$newest_safety")}
find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name 'pre-restore_*' \
  ! -name "${keep_safety:-.}" \
  -mtime +"$KEEP_DAYS" -exec rm -rf {} +
echo "[$(date)] Cleaned up local backups older than $PRUNE_DAYS days"

if [ -n "$FAILED" ]; then
  exit 1
fi

STEP=offsite-prune
offsite_prune
