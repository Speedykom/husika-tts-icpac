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

usage() {
  echo "Usage: $0 [--dry-run] <backup_file>"
  echo "       $0 [--dry-run] --from-offsite <husika_YYYYMMDD_HHMMSS.db>"
  echo ""
  echo "  --from-offsite  download the backup (and its uploads) from OFFSITE_REMOTE"
  echo "                  into $BACKUP_DIR/offsite-restore_<TS>/ and restore that."
  echo "                  Without a name, lists the off-server backups."
  echo "  --dry-run       fetch and validate only: check the DB and the audio files,"
  echo "                  then stop. No downtime and nothing live is changed."
}

# Options may come before or after the backup name: `restore.sh <file>
# --dry-run` must never fall through to a real restore. More than one backup
# name is an error, for the same reason.
FROM_OFFSITE=0
DRY_RUN=0
POSITIONAL=()
while [ $# -gt 0 ]; do
  case $1 in
    --from-offsite) FROM_OFFSITE=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h | --help) usage; exit 0 ;;
    --) shift; POSITIONAL+=("$@"); break ;;
    -*) echo "ERROR: unknown option $1"; usage; exit 1 ;;
    *) POSITIONAL+=("$1"); shift ;;
  esac
done
if [ "${#POSITIONAL[@]}" -gt 1 ]; then
  echo "ERROR: expected one backup, got ${#POSITIONAL[@]}: ${POSITIONAL[*]}"
  usage
  exit 1
fi
set -- "${POSITIONAL[@]+"${POSITIONAL[@]}"}"

if [ "$FROM_OFFSITE" = 1 ]; then
  # shellcheck source=scripts/offsite_lib.sh
  . "$SCRIPT_DIR/offsite_lib.sh"
  offsite_load_config
  offsite_check "" || exit 1  # no retention check when restoring

  if [ -z "${1:-}" ]; then
    usage
    echo ""
    echo "Off-server backups in $OFFSITE_REMOTE (+uploads: an uploads snapshot is restored with it):"
    dbs=$(rclone lsf --files-only --include 'husika_*.db' "$OFFSITE_REMOTE/db" 2>/dev/null | LC_ALL=C sort) || dbs=""
    manifests=$(rclone lsf --files-only --include 'uploads_*.txt' "$OFFSITE_REMOTE/manifests" 2>/dev/null) || manifests=""
    if [ -z "$dbs" ]; then
      echo "  No backups found (or $OFFSITE_REMOTE/db could not be listed)"
    fi
    for f in $dbs; do
      ts=${f#husika_}; ts=${ts%.db}
      if printf '%s\n' "$manifests" | grep -qFx "uploads_$ts.txt"; then
        echo "  $f  +uploads"
      else
        echo "  $f"
      fi
    done
    exit 1
  fi

  name=$(basename "$1")
  if ! printf '%s\n' "$name" | grep -Eqx 'husika_[0-9]{8}_[0-9]{6}\.db'; then
    echo "ERROR: expected a name like husika_20261211_020001.db, got '$name'."
    exit 1
  fi
  ts=${name#husika_}; ts=${ts%.db}
  FETCH_DIR=$BACKUP_DIR/offsite-restore_$(date +%Y%m%d_%H%M%S)

  # Download into backups/offsite-restore_<now>/ with the same names backup.sh
  # uses, so the normal pairing below finds uploads_<TS>/ next to the DB.
  fetch_offsite() {
    mkdir -p "$FETCH_DIR" || return 1
    echo "Downloading $OFFSITE_REMOTE/db/$name ..."
    rclone copyto --retries 3 "$OFFSITE_REMOTE/db/$name" "$FETCH_DIR/$name" || return 1
    # List first, then match: a listing that fails (network, auth) must abort
    # the restore, not be read as "this backup has no uploads".
    local listing
    if ! listing=$(rclone lsf --files-only --include "uploads_$ts.txt" "$OFFSITE_REMOTE/manifests"); then
      echo "ERROR: could not list $OFFSITE_REMOTE/manifests to find this backup's uploads."
      return 1
    fi
    if ! grep -qFx "uploads_$ts.txt" <<<"$listing"; then
      echo "No uploads manifest for this backup off the server: only the DB will be restored."
      return 0
    fi
    rclone copyto --retries 3 "$OFFSITE_REMOTE/manifests/uploads_$ts.txt" \
      "$FETCH_DIR/uploads_$ts.txt" || return 1
    mkdir -p "$FETCH_DIR/uploads_$ts" || return 1
    echo "Downloading $(wc -l <"$FETCH_DIR/uploads_$ts.txt" | tr -d ' ') upload file(s) ..."
    rclone copy --retries 3 --no-traverse --files-from "$FETCH_DIR/uploads_$ts.txt" \
      "$OFFSITE_REMOTE/uploads" "$FETCH_DIR/uploads_$ts" || return 1
    # rclone skips names it can't find, so check that every listed file arrived.
    local missing=0 f
    while IFS= read -r f; do
      [ -z "$f" ] || [ -f "$FETCH_DIR/uploads_$ts/$f" ] || {
        echo "  missing off the server: uploads/$f"
        missing=$((missing + 1))
      }
    done <"$FETCH_DIR/uploads_$ts.txt"
    if [ "$missing" != 0 ]; then
      echo "ERROR: $missing file(s) listed in uploads_$ts.txt are not in $OFFSITE_REMOTE/uploads."
      return 1
    fi
  }
  if ! fetch_offsite; then
    echo "ERROR: download from $OFFSITE_REMOTE failed; nothing live was changed."
    rm -rf "$FETCH_DIR"
    exit 1
  fi
  echo "Downloaded to: $FETCH_DIR"
  set -- "$FETCH_DIR/$name"
fi

if [ -z "${1:-}" ]; then
  usage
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

# merge_wal <db>: fold <db>-wal into <db> (a full checkpoint), so the DB file
# alone holds every write. Returns non-zero if that can't be done or confirmed.
merge_wal() {
  local f=$1
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$f" <<'PY' || return 1
import sqlite3, sys
try:
    con = sqlite3.connect(sys.argv[1])
    busy, logged, done = con.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
    con.close()
    ok = busy == 0 and logged == done
except Exception:
    ok = False
sys.exit(0 if ok else 1)
PY
  elif command -v sqlite3 >/dev/null 2>&1; then
    sqlite3 "$f" 'PRAGMA wal_checkpoint(TRUNCATE)' |
      awk -F'|' '{ exit !($1 == 0 && $2 == $3) }' || return 1
  else
    echo "ERROR: python3 or sqlite3 is needed to read $f's -wal file."
    return 1
  fi
  # Closing the last connection removes the -wal; a non-empty one left over
  # would mean writes that are still not in the DB file.
  [ ! -s "$f-wal" ]
}

# Restore from a scratch copy, never from the backup file in place: opening a
# WAL-mode DB creates -wal/-shm sidecars, which we don't want left next to the
# backup file itself. The same copy is validated, checked and swapped in.
CHECK_DIR=$(mktemp -d)
# Set while the stack is down (see on_exit). DB_SWAP_STARTED is set right
# before the restored DB is renamed into place: once that rename has happened
# ($RESTORE_TMP is gone) the restore is applied, and an interruption only needs
# the stack started. A trap runs after the current command finishes, so this is
# checked on disk rather than with a flag set after the rename.
STACK_DOWN=0
DB_SWAP_STARTED=0
OWN_UPLOADS_OLD=0
RESTORE_TMP=$LIVE_DB.restore-tmp
# The live DB's WAL/SHM are moved here (not deleted) right before the swap, so
# a failed or interrupted swap can put them back. See move_sidecars_aside.
SIDECARS=("$LIVE_DB-wal" "$LIVE_DB-shm")
SIDECAR_OLD=.restore-old
restore_applied() {
  [ "$DB_SWAP_STARTED" = 1 ] && [ ! -e "$RESTORE_TMP" ]
}
on_exit() {
  # From here on nothing may stop the cleanup: a failing echo (no terminal
  # left, see on_hup) or rm must not end the script before the stack is up.
  set +e
  trap '' PIPE
  rm -rf "$CHECK_DIR"
  if [ "$STACK_DOWN" = 1 ]; then
    if restore_applied; then
      trap '' INT TERM HUP
      STACK_DOWN=0
      echo "Interrupted after the restore was applied. Starting the stack."
      if [ "$OWN_UPLOADS_OLD" = 1 ]; then rm -rf "$UPLOADS_OLD" || true; fi
      drop_old_sidecars
      docker compose -f "$DEPLOY_DIR/docker-compose.yml" up -d || true
    else
      abort_restore "restore interrupted or failed unexpectedly"
    fi
  fi
}
trap on_exit EXIT
# A dropped SSH session (SIGHUP) takes the terminal with it: every later write
# fails (a write error, or SIGPIPE when the output goes over a pipe), and under
# `set -e` the first echo of the rollback would end the script, leaving the
# site down. Send the output to a log file instead, then roll back as usual.
INTERRUPT_LOG=$DEPLOY_DIR/restore-interrupted.log
on_hup() {
  trap '' PIPE
  exec >>"$INTERRUPT_LOG" 2>&1 || exec >/dev/null 2>&1
  echo "[$(date)] restore.sh $*: the SSH session dropped (SIGHUP)."
  exit 129
}
trap 'on_hup "$BACKUP_FILE"' HUP
# Ctrl+C or a kill: exit through on_exit, which rolls back and starts the
# stack again, instead of leaving the site down.
trap 'exit 130' INT TERM
cp "$BACKUP_FILE" "$CHECK_DIR/check.db"
# A pre-restore_* safety copy keeps the live DB's -wal from before that restore
# (only after an unclean shutdown). It may hold writes that are not in the DB
# file yet, so undoing the restore must bring them back: merge it into the copy.
# Nightly backups never have one (the SQLite backup API writes a complete file).
if [ -s "$BACKUP_FILE-wal" ]; then
  cp "$BACKUP_FILE-wal" "$CHECK_DIR/check.db-wal"
  if ! merge_wal "$CHECK_DIR/check.db"; then
    echo "ERROR: could not merge $BACKUP_FILE-wal into the database."
    echo "It holds writes that are not in $BACKUP_FILE, so restoring the file alone"
    echo "would lose them — refusing to restore."
    exit 1
  fi
  echo "Merged $BACKUP_FILE-wal (writes not yet in the DB file) into the restored copy."
fi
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
# Same for the live DB's WAL/SHM set aside by an interrupted restore: they may
# hold writes that are not in the DB file yet, so never delete them here.
for sidecar in "${SIDECARS[@]}"; do
  if [ -e "$sidecar$SIDECAR_OLD" ]; then
    echo "ERROR: $sidecar$SIDECAR_OLD exists, left by an interrupted restore."
    echo "If $LIVE_DB is the database from before that restore, move it back to"
    echo "$sidecar; otherwise delete it. Then retry."
    exit 1
  fi
done
# Only a $UPLOADS_OLD this run created may be moved back or deleted below; a
# DB-only restore leaves any leftover one alone.
[ -n "$UPLOADS_SNAPSHOT" ] && OWN_UPLOADS_OLD=1

# Report ratings whose audio file will be missing after the restore. Missing
# files are not fatal (they may predate uploads backups), so only warn, and do
# it before any downtime so the operator can still cancel.
AUDIO_OK=1
if command -v python3 >/dev/null 2>&1; then
  if [ -n "$UPLOADS_SNAPSHOT" ]; then
    mkdir -p "$CHECK_DIR/data"
    ln -s "$(cd "$UPLOADS_SNAPSHOT" && pwd)" "$CHECK_DIR/data/uploads"
    check_data_dir=$CHECK_DIR/data
  else
    check_data_dir=$DEPLOY_DIR/data
  fi
  check_rc=0
  python3 "$SCRIPT_DIR/check_uploads.py" "$CHECK_DIR/check.db" "$check_data_dir" ||
    check_rc=$?
  case $check_rc in
    0) ;;
    1) echo "WARNING: the ratings above will have no audio file after this restore." ;;
    *) echo "WARNING: could not check the audio files of this backup (see above)." ;;
  esac
  [ "$check_rc" = 0 ] || AUDIO_OK=0
fi

if [ "$DRY_RUN" = 1 ]; then
  echo "Dry run: $BACKUP_FILE passed SQLite validation."
  if [ -n "$UPLOADS_SNAPSHOT" ]; then
    echo "Its uploads snapshot is $UPLOADS_SNAPSHOT ($(find "$UPLOADS_SNAPSHOT" -type f | wc -l | tr -d ' ') files)."
  else
    echo "It has no uploads snapshot."
  fi
  echo "Nothing live was changed. Run again without --dry-run to restore it."
  # Exit 2 (not 1): the backup is usable, but some ratings would lose audio.
  [ "$AUDIO_OK" = 1 ] || exit 2
  exit 0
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
STACK_DOWN=1
docker compose -f "$DEPLOY_DIR/docker-compose.yml" down

# Keep the current DB (plus any WAL/SHM sidecars) and uploads so a mistaken
# restore can be undone. backup.sh prunes pre-restore_* folders after
# BACKUP_KEEP_DAYS but always keeps the newest one. The copy is built in
# pre-restore_<TS>.partial and only renamed once complete, so a failed or
# interrupted restore never leaves a half-written copy that backup.sh would
# keep as the newest. The sidecars are usually absent after a clean `down`, so
# copy only the ones that exist. Any copy that fails (e.g. a full disk) aborts
# the restore before anything live changes, and the stack comes back up.
SAFETY_DIR=$BACKUP_DIR/pre-restore_$(date +%Y%m%d_%H%M%S)
SAFETY_PARTIAL=$SAFETY_DIR.partial
# Set (just before) data/uploads receives the restored tree, so a later failure
# can undo it when there were no live uploads to move back.
UPLOADS_SWAPPED=0
HAD_LIVE_UPLOADS=0
[ -d "$LIVE_UPLOADS" ] && HAD_LIVE_UPLOADS=1

# Put the live uploads back if this run moved them aside. Returns non-zero if
# that fails, in which case they are still in $UPLOADS_OLD.
rollback_uploads() {
  if [ "$OWN_UPLOADS_OLD" = 1 ] && [ -d "$UPLOADS_OLD" ]; then
    rm -rf "$LIVE_UPLOADS" || return 1
    mv "$UPLOADS_OLD" "$LIVE_UPLOADS" || return 1
  elif [ "$UPLOADS_SWAPPED" = 1 ] && [ "$HAD_LIVE_UPLOADS" = 0 ]; then
    # There were no live uploads before: remove the restored ones.
    rm -rf "$LIVE_UPLOADS" || return 1
  fi
}

# Rename the live DB's WAL/SHM to *.restore-old. They must not stay next to the
# restored DB (SQLite would replay the old WAL on top of it and corrupt it),
# but deleting them would lose any writes not yet checkpointed into the DB
# file if the swap then failed.
move_sidecars_aside() {
  local sidecar
  for sidecar in "${SIDECARS[@]}"; do
    if [ -e "$sidecar" ]; then
      mv "$sidecar" "$sidecar$SIDECAR_OLD" || return 1
    fi
  done
}

# Put the set-aside WAL/SHM back next to the live DB. Returns non-zero if that
# fails, in which case they are still in *.restore-old.
rollback_sidecars() {
  local sidecar
  for sidecar in "${SIDECARS[@]}"; do
    if [ -e "$sidecar$SIDECAR_OLD" ]; then
      mv "$sidecar$SIDECAR_OLD" "$sidecar" || return 1
    fi
  done
}

# The restored DB is in place: the old WAL/SHM are no longer needed (they are
# kept in the pre-restore_* safety copy).
drop_old_sidecars() {
  local sidecar
  for sidecar in "${SIDECARS[@]}"; do
    rm -f "$sidecar$SIDECAR_OLD" ||
      echo "WARNING: could not remove $sidecar$SIDECAR_OLD; delete it before the next restore."
  done
}

abort_restore() {
  # Don't let a second Ctrl+C interrupt the rollback, and don't run it twice.
  trap '' INT TERM HUP PIPE
  # Every step below checks its own result: a failing echo (no terminal left)
  # must not end the script before the rollback and `up -d` have run.
  set +e
  STACK_DOWN=0
  echo "ERROR: $1 — aborting."
  rm -f "$RESTORE_TMP" || true
  rm -rf "$UPLOADS_TMP" "$SAFETY_PARTIAL" || true
  if ! rollback_sidecars; then
    echo "ERROR: could not move the database's WAL/SHM back from"
    echo "$LIVE_DB-wal$SIDECAR_OLD / -shm$SIDECAR_OLD."
    echo "They may hold recent writes: move them back to $LIVE_DB-wal / -shm by hand"
    echo "before starting the stack, or the app will run without those writes:"
    echo "  docker compose -f $DEPLOY_DIR/docker-compose.yml up -d"
    rollback_uploads ||
      echo "ERROR: the live uploads are also still in $UPLOADS_OLD; move them back to $LIVE_UPLOADS."
    exit 1
  fi
  if ! rollback_uploads; then
    echo "ERROR: could not move $UPLOADS_OLD back to $LIVE_UPLOADS."
    echo "The live database was not modified, but the live uploads are in"
    echo "$UPLOADS_OLD. Move them back by hand, then start the stack:"
    echo "  docker compose -f $DEPLOY_DIR/docker-compose.yml up -d"
    exit 1
  fi
  echo "The live database and uploads were not modified. Restarting the stack on them."
  docker compose -f "$DEPLOY_DIR/docker-compose.yml" up -d ||
    echo "ERROR: could not start the stack; run: docker compose -f $DEPLOY_DIR/docker-compose.yml up -d"
  exit 1
}

if [ -f "$LIVE_DB" ] || { [ -n "$UPLOADS_SNAPSHOT" ] && [ "$HAD_LIVE_UPLOADS" = 1 ]; }; then
  mkdir -p "$SAFETY_PARTIAL" ||
    abort_restore "could not create $SAFETY_PARTIAL"
fi
if [ -f "$LIVE_DB" ]; then
  cp -p "$LIVE_DB" "$SAFETY_PARTIAL"/ ||
    abort_restore "could not save the current database to $SAFETY_PARTIAL"
  for sidecar in "$LIVE_DB"-wal "$LIVE_DB"-shm; do
    if [ -f "$sidecar" ]; then
      cp -p "$sidecar" "$SAFETY_PARTIAL"/ ||
        abort_restore "could not save $sidecar to $SAFETY_PARTIAL"
    fi
  done
fi
if [ -n "$UPLOADS_SNAPSHOT" ] && [ "$HAD_LIVE_UPLOADS" = 1 ]; then
  # A full copy, not hard links: it must not share files with the live tree.
  rsync -a "$LIVE_UPLOADS"/ "$SAFETY_PARTIAL"/uploads/ ||
    abort_restore "could not save the current uploads to $SAFETY_PARTIAL/uploads"
fi
if [ -d "$SAFETY_PARTIAL" ]; then
  mv "$SAFETY_PARTIAL" "$SAFETY_DIR" ||
    abort_restore "could not rename $SAFETY_PARTIAL to $SAFETY_DIR"
  echo "Previous database and uploads saved to: $SAFETY_DIR"
fi

# The validated copy, which includes any -wal merged into it above.
cp "$CHECK_DIR/check.db" "$RESTORE_TMP" ||
  abort_restore "could not copy $BACKUP_FILE to $RESTORE_TMP"

if [ -n "$UPLOADS_SNAPSHOT" ]; then
  # A full copy, so the restored tree shares no files with the snapshot. It is
  # made before anything live changes, so running out of disk aborts cleanly.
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
# it, so move them aside only now, right before swapping the file in. They are
# put back if the swap fails, and deleted once it has succeeded.
move_sidecars_aside ||
  abort_restore "could not move $LIVE_DB's WAL/SHM aside"
DB_SWAP_STARTED=1
mv "$RESTORE_TMP" "$LIVE_DB" ||
  abort_restore "could not move $RESTORE_TMP into place"
drop_old_sidecars
# Both swaps succeeded; the old uploads are kept in $SAFETY_DIR/uploads.
if [ "$OWN_UPLOADS_OLD" = 1 ]; then
  rm -rf "$UPLOADS_OLD" ||
    echo "WARNING: could not remove $UPLOADS_OLD; delete it before the next restore."
fi
docker compose -f "$DEPLOY_DIR/docker-compose.yml" up -d
STACK_DOWN=0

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
