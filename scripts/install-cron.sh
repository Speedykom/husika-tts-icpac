#!/bin/bash
# Run on the server only. Paths are hardcoded to /srv/husika (where the compose
# stack lives) and it writes to /etc/cron.d and /var/log — do not run locally.
set -euo pipefail

# Only the deploy dir is set here. CONTAINER, DB_PATH and BACKUP_KEEP_DAYS are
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
echo "Cron job installed. Daily backup runs at 2:00 AM."
echo "Logs: /var/log/husika-backup.log"
echo "Backups stored in: $DEPLOY_DIR/backups/"
