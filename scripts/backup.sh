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

# Ensure a stale temp copy is never left behind if the backup fails partway.
trap 'rm -f "$TMP_DB"; rm -rf "$UPLOADS_PARTIAL"' EXIT

mkdir -p "$BACKUP_DIR"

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

# A failed snapshot (e.g. rsync not installed yet) must not stop pruning: the
# DB backup was still saved, so skipping the prune would add a file every night
# and delete none until the disk fills. Prune as usual, but the rule below
# always keeps the newest snapshot and its DB, so the last good pair survives.
SNAPSHOT_OK=1
if ! snapshot_uploads; then
  SNAPSHOT_OK=0
  echo "[$(date)] ERROR: uploads snapshot failed. The DB backup $BACKUP_FILE was kept."
fi

# Remove backups older than KEEP_DAYS: DB files and their uploads snapshots.
# The newest uploads snapshot and its DB are always kept, however old, so a
# run of failed snapshots never prunes away the last complete pair.
newest_snap=$(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name 'uploads_*' \
  ! -name '*.partial' | sort | tail -n 1)
keep_snap=${newest_snap:+$(basename "$newest_snap")}
keep_db=${keep_snap:+husika_${keep_snap#uploads_}.db}
find "$BACKUP_DIR" -name "husika_*.db" ! -name "${keep_db:-.}" \
  -mtime +"$KEEP_DAYS" -delete
find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name 'uploads_*' \
  ! -name "${keep_snap:-.}" -mtime +"$KEEP_DAYS" -exec rm -rf {} +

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
echo "[$(date)] Cleaned up backups older than $KEEP_DAYS days"

if [ "$SNAPSHOT_OK" != 1 ]; then
  echo "[$(date)] ERROR: this run has no uploads snapshot; see the error above."
  exit 1
fi
