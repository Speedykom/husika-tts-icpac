# shellcheck shell=bash
# Off-server backup settings and checks, shared by backup.sh and restore.sh.
# Sourced, not run. The caller must define env_value and ENV_FILE first.
#
# The off-server copy goes through rclone, so the provider (MinIO, Garage,
# Ceph RGW, SeaweedFS, any S3-compatible store, or an SFTP host) is set in
# rclone's config, not in code. Credentials live only in that root-only file:
# .env names the remote and path, never a key.
#
# Layout under OFFSITE_REMOTE:
#   db/husika_<TS>.db           one per nightly run, pruned after OFFSITE_KEEP_DAYS
#   manifests/uploads_<TS>.txt  file list of that run's uploads snapshot, same retention
#   uploads/<file>              shared pool of upload files, never pruned
# Uploads are write-once (timestamped names, never edited or deleted by the
# app), so one shared pool plus a per-run list rebuilds any snapshot exactly
# without storing a full copy of the uploads every night.

offsite_load_config() {
  OFFSITE_REMOTE=${OFFSITE_REMOTE:-$(env_value OFFSITE_REMOTE)}
  OFFSITE_REMOTE=${OFFSITE_REMOTE%/}
  OFFSITE_KEEP_DAYS=${OFFSITE_KEEP_DAYS:-$(env_value OFFSITE_KEEP_DAYS)}
  OFFSITE_KEEP_DAYS=${OFFSITE_KEEP_DAYS:-30}
  # rclone reads RCLONE_CONFIG itself; export it so every rclone call uses it.
  RCLONE_CONFIG=${RCLONE_CONFIG:-$(env_value RCLONE_CONFIG)}
  RCLONE_CONFIG=${RCLONE_CONFIG:-/root/.config/rclone/rclone.conf}
  export RCLONE_CONFIG
}

# offsite_check <local_keep_days or "">: print a clear error and return 1 if the
# off-server copy can't run. With local_keep_days, also check that off-server
# retention is at least as long as local retention.
offsite_check() {
  if [ -z "$OFFSITE_REMOTE" ]; then
    echo "ERROR: OFFSITE_REMOTE is not set in $ENV_FILE (e.g. husika-minio:husika-backups/prod)."
    echo "See docs/backup-restore.md, 'One-time server setup'."
    return 1
  fi
  case $OFFSITE_REMOTE in
    :*)
      # rclone's ":backend,key=value:" form puts credentials on the command
      # line, where ps and the log would show them.
      echo "ERROR: OFFSITE_REMOTE must name a remote defined in $RCLONE_CONFIG, not an inline ':backend,...:' remote."
      return 1
      ;;
    *?:*) ;;
    *)
      echo "ERROR: OFFSITE_REMOTE must be <rclone remote>:<bucket>/<path>, got '$OFFSITE_REMOTE'."
      return 1
      ;;
  esac
  case $OFFSITE_KEEP_DAYS in
    '' | *[!0-9]*)
      echo "ERROR: OFFSITE_KEEP_DAYS must be a whole number of days, got '$OFFSITE_KEEP_DAYS'."
      return 1
      ;;
  esac
  if [ -n "${1:-}" ] && [ "$OFFSITE_KEEP_DAYS" -lt "$1" ]; then
    echo "ERROR: OFFSITE_KEEP_DAYS ($OFFSITE_KEEP_DAYS) is shorter than BACKUP_KEEP_DAYS ($1)."
    echo "The off-server copy must be kept at least as long as the local one."
    return 1
  fi
  if ! command -v rclone >/dev/null 2>&1; then
    echo "ERROR: rclone is not installed (apt-get install rclone)."
    return 1
  fi
  if [ ! -r "$RCLONE_CONFIG" ]; then
    echo "ERROR: rclone config not found or not readable at $RCLONE_CONFIG."
    echo "Create it as root with mode 600 (see docs/backup-restore.md)."
    return 1
  fi
  if [ -n "$(find "$RCLONE_CONFIG" \( -perm -004 -o -perm -040 \) 2>/dev/null)" ]; then
    echo "WARNING: $RCLONE_CONFIG holds credentials but is readable by others; run: chmod 600 $RCLONE_CONFIG"
  fi
  # Capture the list, then match it: with pipefail, `rclone listremotes |
  # grep -q` fails at random when grep exits early and rclone gets SIGPIPE.
  local remote=${OFFSITE_REMOTE%%:*} remotes
  if ! remotes=$(rclone listremotes 2>/dev/null); then
    echo "ERROR: rclone could not read $RCLONE_CONFIG (rclone listremotes failed)."
    return 1
  fi
  if ! grep -qFx "$remote:" <<<"$remotes"; then
    echo "ERROR: rclone remote '$remote' is not defined in $RCLONE_CONFIG."
    return 1
  fi
}
