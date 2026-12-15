#!/bin/bash
# Run on the server only. Paths are hardcoded to /srv/husika (where the compose
# stack lives) and it writes to /etc/cron.d and /var/log — do not run locally.
set -euo pipefail

# Only the deploy dir is set here. CONTAINER, DB_PATH, BACKUP_KEEP_DAYS and the
# off-server/alert settings (OFFSITE_*, RCLONE_CONFIG, HEALTHCHECK_URL) are
# deliberately not passed on the cron line: an env var there would override
# $DEPLOY_DIR/.env, so backup.sh reads them from .env (falling back to its own
# defaults) and changing them in .env takes effect without reinstalling cron.
DEPLOY_DIR=/srv/husika

chmod +x "$DEPLOY_DIR/scripts/backup.sh" "$DEPLOY_DIR/scripts/restore.sh"

# Install daily cron job at 2am
cat > /etc/cron.d/husika-backup << EOF
# Daily backup of husika TTS database at 2:00 AM
0 2 * * * root DEPLOY_DIR=$DEPLOY_DIR $DEPLOY_DIR/scripts/backup.sh >> /var/log/husika-backup.log 2>&1
EOF

chmod 644 /etc/cron.d/husika-backup

# Rotate the backup log weekly, keeping 12 weeks. The log is root-only: it
# names backup paths and the off-server remote (never credentials).
install -m 644 "$DEPLOY_DIR/scripts/husika-backup.logrotate" /etc/logrotate.d/husika-backup
touch /var/log/husika-backup.log
chmod 640 /var/log/husika-backup.log
if command -v logrotate >/dev/null 2>&1; then
  logrotate --debug /etc/logrotate.d/husika-backup >/dev/null 2>&1 ||
    echo "WARNING: logrotate rejected /etc/logrotate.d/husika-backup; check it with: logrotate --debug /etc/logrotate.d/husika-backup"
else
  echo "WARNING: logrotate is not installed (apt-get install logrotate); the backup log will not be rotated."
fi

echo "Cron job installed. Daily backup runs at 2:00 AM."
echo "Logs: /var/log/husika-backup.log (rotated weekly by /etc/logrotate.d/husika-backup)"
echo "Backups stored in: $DEPLOY_DIR/backups/"

# Not fatal: cron is installed either way, but tell the operator now rather
# than at the first 02:00 failure.
for tool in rclone curl rsync; do
  command -v "$tool" >/dev/null 2>&1 ||
    echo "WARNING: $tool is not installed; backup.sh needs it (apt-get install $tool)."
done
grep -q '^[[:space:]]*OFFSITE_REMOTE=.' "$DEPLOY_DIR/.env" 2>/dev/null ||
  echo "WARNING: OFFSITE_REMOTE is not set in $DEPLOY_DIR/.env; every run will fail until it is."
grep -q '^[[:space:]]*HEALTHCHECK_URL=.' "$DEPLOY_DIR/.env" 2>/dev/null ||
  echo "WARNING: HEALTHCHECK_URL is not set in $DEPLOY_DIR/.env; failed or missed backups will not alert."
echo "Test it now: sudo DEPLOY_DIR=$DEPLOY_DIR $DEPLOY_DIR/scripts/backup.sh"
