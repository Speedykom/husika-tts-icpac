#!/bin/bash
set -euo pipefail

DEPLOY_DIR=${DEPLOY_DIR:-/srv/husika}
BACKUP_DIR=$DEPLOY_DIR/backups
ENV_FILE=$DEPLOY_DIR/.env

# Read one KEY=value from the deploy .env without executing it (see backup.sh).
env_value() {
  [ -f "$ENV_FILE" ] || return 0
  sed -n "s/^[[:space:]]*$1=//p" "$ENV_FILE" | tail -n 1 |
    sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}

# Host-side live DB: ./data is bind-mounted to the container's data dir, so the
# file name follows DB_PATH, exactly as in backup.sh.
DB_PATH=${DB_PATH:-$(env_value DB_PATH)}
DB_PATH=${DB_PATH:-/app/data/husika.db}
LIVE_DB=$DEPLOY_DIR/data/$(basename "$DB_PATH")
# Uploaded audio (ratings.audio_file = uploads/<name>), see backup.sh.
LIVE_UPLOADS=$DEPLOY_DIR/data/uploads
UPLOADS_TMP=$LIVE_UPLOADS.restore-tmp
UPLOADS_OLD=$LIVE_UPLOADS.pre-restore
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

if [ -z "${1:-}" ]; then
  echo "Usage: $0 <backup_file>"
  echo ""
  echo "Available backups (+uploads: an uploads snapshot is restored with it):"
  found=0
  for f in "$BACKUP_DIR"/husika_*.db; do
    [ -f "$f" ] || continue
    found=1
    snap=${f%.db}
    snap=$BACKUP_DIR/uploads_${snap##*/husika_}
    if [ -d "$snap" ]; then echo "  $f  +uploads"; else echo "  $f"; fi
  done
  [ "$found" = 1 ] || echo "  No backups found in $BACKUP_DIR"
  exit 1
fi

BACKUP_FILE=$1

if [ ! -f "$BACKUP_FILE" ]; then
  echo "ERROR: file not found: $BACKUP_FILE"
  exit 1
fi

# Validate the backup before touching the live DB. This is the destructive step,
# so refuse a truncated or non-SQLite file rather than silently replacing good
# data. We validate up front so a bad file never triggers any downtime.
validate_sqlite() {
  local f=$1
  # Cheap header check: every valid SQLite DB starts with this 16-byte magic.
  if [ "$(head -c 15 "$f")" != "SQLite format 3" ]; then
    return 1
  fi
  # Deeper integrity check when a SQLite-capable tool is on the host.
  if command -v sqlite3 >/dev/null 2>&1; then
    [ "$(sqlite3 "$f" 'PRAGMA integrity_check')" = "ok" ]
  elif command -v python3 >/dev/null 2>&1; then
    python3 - "$f" <<'PY'
import sqlite3, sys
try:
    con = sqlite3.connect(sys.argv[1])
    ok = con.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
    con.close()
except Exception:
    ok = False
sys.exit(0 if ok else 1)
PY
  fi
}

# Check a scratch copy: opening a WAL-mode DB creates -wal/-shm sidecars, which
# we don't want left next to the backup file itself.
CHECK_DIR=$(mktemp -d)
trap 'rm -rf "$CHECK_DIR"' EXIT
cp "$BACKUP_FILE" "$CHECK_DIR/check.db"
if ! validate_sqlite "$CHECK_DIR/check.db"; then
  echo "ERROR: $BACKUP_FILE failed SQLite validation — refusing to restore."
  exit 1
fi

# Find the uploads snapshot that belongs to this backup: uploads_<TS>/ for
# husika_<TS>.db (made by the same backup.sh run), or uploads/ inside a
# pre-restore_* folder when undoing a restore. Older backups have none: then
# only the DB is restored and data/uploads is left exactly as it is.
UPLOADS_SNAPSHOT=""
backup_name=$(basename "$BACKUP_FILE")
backup_parent=$(dirname "$BACKUP_FILE")
case $(basename "$backup_parent") in
  pre-restore_*) candidate=$backup_parent/uploads ;;
  *)
    case $backup_name in
      husika_*.db)
        candidate=${backup_name#husika_}
        candidate=$backup_parent/uploads_${candidate%.db}
        ;;
      *) candidate="" ;;
    esac
    ;;
esac
if [ -n "$candidate" ] && [ -d "$candidate" ]; then
  UPLOADS_SNAPSHOT=$candidate
fi

if [ -n "$UPLOADS_SNAPSHOT" ] && ! command -v rsync >/dev/null 2>&1; then
  echo "ERROR: rsync is needed to restore $UPLOADS_SNAPSHOT (apt-get install rsync)."
  exit 1
fi
# A leftover uploads.pre-restore means an earlier restore was interrupted
# between its two renames: it may be the only copy of the live uploads, so
# never delete it automatically.
if [ -n "$UPLOADS_SNAPSHOT" ] && [ -e "$UPLOADS_OLD" ]; then
  echo "ERROR: $UPLOADS_OLD exists, left by an interrupted restore."
  echo "Check it, move it back to $LIVE_UPLOADS or delete it, then retry."
  exit 1
fi

# Report ratings whose audio file will be missing after the restore. Missing
# files are not fatal (they may predate uploads backups), so only warn, and do
# it before any downtime so the operator can still cancel.
if command -v python3 >/dev/null 2>&1; then
  if [ -n "$UPLOADS_SNAPSHOT" ]; then
    mkdir -p "$CHECK_DIR/data"
    ln -s "$(cd "$UPLOADS_SNAPSHOT" && pwd)" "$CHECK_DIR/data/uploads"
    check_data_dir=$CHECK_DIR/data
  else
    check_data_dir=$DEPLOY_DIR/data
  fi
  python3 "$SCRIPT_DIR/check_uploads.py" "$CHECK_DIR/check.db" "$check_data_dir" ||
    echo "WARNING: the ratings above will have no audio file after this restore."
fi

echo "Restoring from: $BACKUP_FILE"
if [ -n "$UPLOADS_SNAPSHOT" ]; then
  echo "Uploads from:   $UPLOADS_SNAPSHOT (replaces $LIVE_UPLOADS)"
else
  echo "No uploads snapshot for this backup: $LIVE_UPLOADS is left unchanged."
fi
echo "This will restart the app. Press Ctrl+C within 5 seconds to cancel."
sleep 5

# Intentionally brings the whole stack down (app + Caddy), so the public site
# returns 502 for the duration of the restore. This is an accepted maintenance
# window: it guarantees no process holds husika.db open while we swap the file.
docker compose -f "$DEPLOY_DIR/docker-compose.yml" down

# Keep the current DB (plus any WAL/SHM sidecars) so a mistaken restore can be
# undone. Named outside the husika_*.db pattern so backup.sh never prunes it.
# The sidecars are usually absent after a clean `down`, so copy only the ones
# that exist; any copy that does fail (e.g. a full disk) aborts the restore
# before the live DB is touched, and the stack is brought back up on it.
RESTORE_TMP=$LIVE_DB.restore-tmp
# Set once the live uploads dir has been swapped out (see below), so a later
# failure can put it back.
UPLOADS_SWAPPED=0
HAD_LIVE_UPLOADS=0
abort_restore() {
  echo "ERROR: $1 — aborting."
  rm -f "$RESTORE_TMP"
  rm -rf "$UPLOADS_TMP"
  if [ "$UPLOADS_SWAPPED" = 1 ]; then
    rm -rf "$LIVE_UPLOADS"
    if [ "$HAD_LIVE_UPLOADS" = 1 ]; then
      mv "$UPLOADS_OLD" "$LIVE_UPLOADS" ||
        echo "ERROR: could not move $UPLOADS_OLD back to $LIVE_UPLOADS; do it by hand."
    fi
  fi
  echo "The live database and uploads were not modified. Restarting the stack on them."
  docker compose -f "$DEPLOY_DIR/docker-compose.yml" up -d
  exit 1
}
if [ -f "$LIVE_DB" ]; then
  SAFETY_DIR=$BACKUP_DIR/pre-restore_$(date +%Y%m%d_%H%M%S)
  mkdir -p "$SAFETY_DIR" ||
    abort_restore "could not create $SAFETY_DIR"
  cp -p "$LIVE_DB" "$SAFETY_DIR"/ ||
    abort_restore "could not save the current database to $SAFETY_DIR"
  for sidecar in "$LIVE_DB"-wal "$LIVE_DB"-shm; do
    if [ -f "$sidecar" ]; then
      cp -p "$sidecar" "$SAFETY_DIR"/ ||
        abort_restore "could not save $sidecar to $SAFETY_DIR"
    fi
  done
  echo "Previous database saved to: $SAFETY_DIR"
fi

cp "$BACKUP_FILE" "$RESTORE_TMP" ||
  abort_restore "could not copy $BACKUP_FILE to $RESTORE_TMP"

if [ -n "$UPLOADS_SNAPSHOT" ]; then
  # Full copies, not hard links: the safety copy and the restored tree must not
  # share files with the snapshot or with each other. Both copies are made
  # before anything live changes, so running out of disk here aborts cleanly.
  if [ -d "$LIVE_UPLOADS" ]; then
    HAD_LIVE_UPLOADS=1
    SAFETY_DIR=${SAFETY_DIR:-$BACKUP_DIR/pre-restore_$(date +%Y%m%d_%H%M%S)}
    mkdir -p "$SAFETY_DIR" ||
      abort_restore "could not create $SAFETY_DIR"
    rsync -a "$LIVE_UPLOADS"/ "$SAFETY_DIR"/uploads/ ||
      abort_restore "could not save the current uploads to $SAFETY_DIR/uploads"
    echo "Previous uploads saved to: $SAFETY_DIR/uploads"
  fi
  rm -rf "$UPLOADS_TMP"
  rsync -a "$UPLOADS_SNAPSHOT"/ "$UPLOADS_TMP"/ ||
    abort_restore "could not copy $UPLOADS_SNAPSHOT to $UPLOADS_TMP"

  # Swap the staged uploads in with two renames inside data/. Done before the
  # DB swap because it is the easier one to roll back if the DB swap fails.
  if [ "$HAD_LIVE_UPLOADS" = 1 ]; then
    mv "$LIVE_UPLOADS" "$UPLOADS_OLD" ||
      abort_restore "could not move $LIVE_UPLOADS aside"
  fi
  UPLOADS_SWAPPED=1
  mv "$UPLOADS_TMP" "$LIVE_UPLOADS" ||
    abort_restore "could not move $UPLOADS_TMP into place"
fi

# The app runs SQLite in WAL mode. A -wal/-shm left by the old DB (e.g. after an
# unclean shutdown) would be replayed on top of the restored file and corrupt
# it, so remove them only now, right before swapping the file in.
rm -f "$LIVE_DB"-wal "$LIVE_DB"-shm
mv "$RESTORE_TMP" "$LIVE_DB" ||
  abort_restore "could not move $RESTORE_TMP into place"
# Both swaps succeeded; the old uploads are kept in $SAFETY_DIR/uploads.
UPLOADS_SWAPPED=0
rm -rf "$UPLOADS_OLD" ||
  echo "WARNING: could not remove $UPLOADS_OLD; delete it before the next restore."
docker compose -f "$DEPLOY_DIR/docker-compose.yml" up -d

# `up -d` returns as soon as containers start, not once the app is serving.
# Poll the compose healthcheck so "Restore complete" only prints when the app
# is actually healthy. Cap the wait so a failed start errors out instead of
# hanging (healthcheck: 30s start_period + 30s interval, so ~120s is ample).
echo "Waiting for the app to become healthy..."
app_cid=$(docker compose -f "$DEPLOY_DIR/docker-compose.yml" ps -q app || true)
health=""
for _ in $(seq 1 60); do
  health=$(docker inspect --format '{{.State.Health.Status}}' "$app_cid" 2>/dev/null || true)
  [ "$health" = "healthy" ] && break
  [ "$health" = "unhealthy" ] && break
  sleep 2
done

if [ "$health" != "healthy" ]; then
  echo "ERROR: app did not become healthy after restore (status: ${health:-unknown})."
  echo "Inspect with: docker compose -f $DEPLOY_DIR/docker-compose.yml logs app"
  exit 1
fi

echo "[$(date)] Restore complete from $BACKUP_FILE"
