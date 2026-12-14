#!/bin/bash
# End-to-end tests for scripts/backup.sh and scripts/restore.sh (HT-67, HT-80,
# HT-81).
#
# Each run builds a scratch DEPLOY_DIR (data/husika.db in WAL mode, data/uploads,
# a .env with JSON/spaces/$ values) and runs the real scripts with the stubs in
# tests/backup/stubs first on PATH: docker (exec runs the SQLite backup on the
# host; compose/inspect are logged), rsync and mv (fail on demand via FAIL_RSYNC
# / FAIL_MV globs, or send the script SIGTERM after the call via KILL_RSYNC /
# KILL_MV), sleep (skips restore.sh's waits), rclone (remotes are dirs under
# $RCLONE_STUB_ROOT; fails on demand via FAIL_RCLONE), curl (records each
# health ping in $CURL_LOG; fails when FAIL_CURL is set) and flock (flock(2)
# via Python, as util-linux flock is missing on macOS).
#
# Needs bash, python3 and rsync. Usage: tests/backup/run.sh [scripts_dir]
# Exits non-zero if any check fails; the work dir is kept for inspection then.
# Checks are condition strings run through eval, so variables and helpers used
# only inside them look unused to shellcheck.
# shellcheck disable=SC2034,SC2329
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPTS=$(cd "${1:-$HERE/../../scripts}" && pwd)
STUBS=$HERE/stubs
WORK=$(mktemp -d)
cd "$WORK" || exit 1
export REAL_RSYNC REAL_MV
REAL_RSYNC=$(command -v rsync) || { echo "rsync not found"; exit 2; }
REAL_MV=$(command -v mv)
# Settings from the caller's environment would override the test .env.
unset OFFSITE_REMOTE OFFSITE_KEEP_DAYS RCLONE_CONFIG HEALTHCHECK_URL FAIL_RCLONE FAIL_CURL
# Fake credentials and ping token: none of them may appear in a log or an alert.
SECRET_KEY_ID=AKIAFAKEKEYID0000001
SECRET_KEY=fakeSecretKey/0000+TopSecret
HC_TOKEN=0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0
PASS=0
FAIL=0
ok() { echo "  PASS: $1"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL: $1"; FAIL=$((FAIL + 1)); }
# check <description> <shell condition>
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
# ls -i is portable across GNU and BSD (stat's flags are not).
# shellcheck disable=SC2012
inode() { ls -i "$1" | awk '{print $1}'; }
# last <glob matches...>: the newest by name (timestamps sort lexically).
last() { local f=""; for f in "$@"; do :; done; echo "$f"; }
# count <glob matches...>: how many actually exist.
count() { local n=0 f; for f in "$@"; do [ -e "$f" ] && n=$((n + 1)); done; echo "$n"; }
same_mtime() { [ ! "$1" -nt "$2" ] && [ ! "$2" -nt "$1" ]; }
# sql <db> <statement>: run one statement and print the rows.
sql() {
  python3 -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1]); r = c.execute(sys.argv[2]).fetchall(); c.commit(); c.close()
print("\n".join("|".join(map(str, x)) for x in r))' "$@"
}
# tree_sum <dir>: one line per file with its checksum, to compare trees.
tree_sum() {
  (cd "$1" && find . -type f | sort | while read -r f; do echo "$f $(cksum <"$f")"; done)
}

new_deploy() {
  export DEPLOY_DIR STUB_LOG RCLONE_STUB_ROOT CURL_LOG
  DEPLOY_DIR=$(mktemp -d "$WORK/deploy.XXXX")
  STUB_LOG=$DEPLOY_DIR/stub.log
  CURL_LOG=$DEPLOY_DIR/curl.log
  RCLONE_STUB_ROOT=$DEPLOY_DIR/remote-root
  : >"$STUB_LOG"
  : >"$CURL_LOG"
  mkdir -p "$DEPLOY_DIR/data/uploads" "$RCLONE_STUB_ROOT"
  # Stands in for the root-only /root/.config/rclone/rclone.conf.
  printf '[husika-minio]\ntype = s3\nprovider = Minio\nendpoint = https://minio.internal:9000\naccess_key_id = %s\nsecret_access_key = %s\n' \
    "$SECRET_KEY_ID" "$SECRET_KEY" >"$DEPLOY_DIR/rclone.conf"
  chmod 600 "$DEPLOY_DIR/rclone.conf"
  # shellcheck disable=SC2016  # the literal $ is part of the test value
  printf 'CONTAINER=husika-app-1\nBACKUP_KEEP_DAYS=7\nTOPOSA_MODELS={"a":"b c $x"}\n' >"$DEPLOY_DIR/.env"
  printf 'OFFSITE_REMOTE=husika-minio:husika-backups/prod\nOFFSITE_KEEP_DAYS=30\nRCLONE_CONFIG=%s\nHEALTHCHECK_URL="https://hc.example.org/ping/%s"\n' \
    "$DEPLOY_DIR/rclone.conf" "$HC_TOKEN" >>"$DEPLOY_DIR/.env"
  touch "$DEPLOY_DIR/docker-compose.yml"
  sql "$DEPLOY_DIR/data/husika.db" "PRAGMA journal_mode=WAL" >/dev/null
  sql "$DEPLOY_DIR/data/husika.db" "CREATE TABLE ratings (reviewer TEXT, language TEXT, phrase TEXT, rating INTEGER, comment TEXT, timestamp TEXT, audio_file TEXT)" >/dev/null
  echo one >"$DEPLOY_DIR/data/uploads/audio_1.wav"
  echo two >"$DEPLOY_DIR/data/uploads/audio_2.wav"
  sql "$DEPLOY_DIR/data/husika.db" "INSERT INTO ratings VALUES ('ann','toq','p1',5,'','t1','uploads/audio_1.wav'),('ann','toq','p2',4,'','t2','uploads/audio_2.wav'),('bob','toq','p3',3,'','t3',NULL)" >/dev/null
}
backup() { PATH="$STUBS:$PATH" "$SCRIPTS/backup.sh"; }
restore() { PATH="$STUBS:$PATH" "$SCRIPTS/restore.sh" "$@"; }
B() { echo "$DEPLOY_DIR/backups"; }
# R: the stub's directory for OFFSITE_REMOTE (husika-minio:husika-backups/prod).
R() { echo "$RCLONE_STUB_ROOT/husika-minio/husika-backups/prod"; }
# set_env KEY VALUE / unset_env KEY: edit the deploy .env.
unset_env() { grep -v "^$1=" "$DEPLOY_DIR/.env" >"$DEPLOY_DIR/.env.new"; "$REAL_MV" "$DEPLOY_DIR/.env.new" "$DEPLOY_DIR/.env"; }
set_env() { unset_env "$1"; echo "$1=$2" >>"$DEPLOY_DIR/.env"; }
# pings: the URL suffixes pinged so far, space-separated ("start ok" etc.).
pings() {
  sed "s|^https://hc.example.org/ping/$HC_TOKEN||" "$CURL_LOG" | cut -f1 |
    sed -e 's|^/||' -e 's|^$|ok|' | tr '\n' ' ' | sed 's/ $//'
}
no_secrets() { ! grep -qF -e "$SECRET_KEY_ID" -e "$SECRET_KEY" -e "$HC_TOKEN" "$1"; }
# Backup timestamps have 1 s resolution: wait so each run gets its own.
next_second() { sleep 1.1; }

echo "== 1. normal backup: pair + link-dest"
new_deploy
touch -t 202001010000 "$DEPLOY_DIR/data/uploads"   # last upload long ago
backup > out1.txt 2>&1; rc=$?
check "backup exit 0" "[ $rc = 0 ]"
db1=$(last "$(B)"/husika_*.db); ts1=${db1##*/husika_}; ts1=${ts1%.db}
check "uploads snapshot pairs with DB ($ts1)" "[ -f '$(B)/uploads_$ts1/audio_1.wav' ]"
check "snapshot mtime == its DB mtime (not the old source mtime)" "same_mtime '$db1' '$(B)/uploads_$ts1'"
check "no .partial left" "! ls -d '$(B)'/*.partial 2>/dev/null"
check ".env with JSON/spaces/\$ did not break it" "grep -q 'Backup saved' out1.txt"
next_second
echo three > "$DEPLOY_DIR/data/uploads/audio_3.wav"
backup > out2.txt 2>&1; rc=$?
check "second backup exit 0" "[ $rc = 0 ]"
db2=$(last "$(B)"/husika_*.db); ts2=${db2##*/husika_}; ts2=${ts2%.db}
check "two distinct pairs" "[ '$ts1' != '$ts2' ] && [ -d '$(B)/uploads_$ts2' ]"
check "unchanged file is a hard link to previous snapshot" "[ $(inode "$(B)/uploads_$ts1/audio_1.wav") = $(inode "$(B)/uploads_$ts2/audio_1.wav") ]"
check "new file only in new snapshot" "[ -f '$(B)/uploads_$ts2/audio_3.wav' ] && [ ! -e '$(B)/uploads_$ts1/audio_3.wav' ]"
check "snapshot not hard-linked to LIVE file" "[ $(inode "$DEPLOY_DIR/data/uploads/audio_1.wav") != $(inode "$(B)/uploads_$ts2/audio_1.wav") ]"
check "no stray backup_tmp.db" "[ ! -e '$DEPLOY_DIR/data/backup_tmp.db' ]"

echo "== 2. normal restore of a paired backup"
# Diverge live state: change a rating, delete a file, add a file.
sql "$DEPLOY_DIR/data/husika.db" "UPDATE ratings SET rating=1 WHERE phrase='p1'"
rm "$DEPLOY_DIR/data/uploads/audio_2.wav"; echo four > "$DEPLOY_DIR/data/uploads/audio_4.wav"
before_live=$(tree_sum "$DEPLOY_DIR/data/uploads")
: > "$STUB_LOG"
restore "$db1" > out3.txt 2>&1; rc=$?
check "restore exit 0" "[ $rc = 0 ]"
check "live uploads == snapshot $ts1" "[ \"\$(tree_sum '$DEPLOY_DIR/data/uploads')\" = \"\$(tree_sum '$(B)/uploads_$ts1')\" ]"
check "DB restored (p1 rating back to 5)" "[ \"\$(sql '$DEPLOY_DIR/data/husika.db' \"SELECT rating FROM ratings WHERE phrase='p1'\")\" = 5 ]"
safety=$(last "$(B)"/pre-restore_*)
check "safety copy has old DB" "[ -f '$safety/husika.db' ]"
check "safety copy has old uploads (incl. audio_4)" "[ \"\$(tree_sum '$safety/uploads')\" = \"\$before_live\" ]"
check "no uploads.pre-restore / restore-tmp left" "[ ! -e '$DEPLOY_DIR/data/uploads.pre-restore' ] && [ ! -e '$DEPLOY_DIR/data/uploads.restore-tmp' ] && [ ! -e '$DEPLOY_DIR/data/husika.db.restore-tmp' ]"
check "stack went down then up" "grep -q 'compose.* down' '$STUB_LOG' && grep -q 'compose.* up -d' '$STUB_LOG'"
check "check reported all present" "grep -q 'OK: all 2 rating audio files' out3.txt"
check "restored files are not hard links into the snapshot" "[ $(inode "$DEPLOY_DIR/data/uploads/audio_1.wav") != $(inode "$(B)/uploads_$ts1/audio_1.wav") ]"
check "listing marks +uploads" "{ restore 2>&1 || true; } | grep -q 'husika_$ts1.db  +uploads'"

echo "== 3. undo via pre-restore folder"
next_second # real restores take >5 s; with sleep stubbed they could share a pre-restore_<TS>
restore "$safety/husika.db" > out3b.txt 2>&1; rc=$?
check "undo exit 0" "[ $rc = 0 ]"
check "uploads back to pre-restore state" "[ \"\$(tree_sum '$DEPLOY_DIR/data/uploads')\" = \"\$before_live\" ]"

echo "== 4. restore of an old DB-only backup"
cp "$db1" "$(B)/husika_20200101_000000.db"
touch "$(B)/husika_20200101_000000.db"
echo five > "$DEPLOY_DIR/data/uploads/audio_5.wav"
before_live=$(tree_sum "$DEPLOY_DIR/data/uploads")
next_second
restore "$(B)/husika_20200101_000000.db" > out4.txt 2>&1; rc=$?
check "DB-only restore exit 0" "[ $rc = 0 ]"
check "says uploads left unchanged" "grep -q 'No uploads snapshot for this backup' out4.txt"
check "live uploads untouched" "[ \"\$(tree_sum '$DEPLOY_DIR/data/uploads')\" = \"\$before_live\" ]"
check "check reports audio_2 missing" "grep -q 'MISSING: 1 of 2' out4.txt && grep -q 'uploads/audio_2.wav' out4.txt"
newest=$(last "$(B)"/pre-restore_*)
check "DB-only safety copy has no uploads/ dir" "[ ! -e '$newest/uploads' ] && [ -f '$newest/husika.db' ]"

echo "== 5. failed uploads copy during restore"
for case in "staging:*uploads.restore-tmp/" "safety:*pre-restore_*/uploads/"; do
  name=${case%%:*}; pat=${case#*:}
  sql "$DEPLOY_DIR/data/husika.db" "UPDATE ratings SET comment='live-$name' WHERE phrase='p1'"
  live_db=$(sql "$DEPLOY_DIR/data/husika.db" "SELECT comment FROM ratings WHERE phrase='p1'")
  live_up=$(tree_sum "$DEPLOY_DIR/data/uploads")
  n_pre=$(count "$(B)"/pre-restore_*)
  : > "$STUB_LOG"; next_second
  FAIL_RSYNC=$pat restore "$db2" > "out5-$name.txt" 2>&1; rc=$?
  check "[$name] restore exits non-zero" "[ $rc != 0 ]"
  check "[$name] went through abort_restore" "grep -q 'aborting' out5-$name.txt"
  check "[$name] live DB untouched" "[ \"\$(sql '$DEPLOY_DIR/data/husika.db' \"SELECT comment FROM ratings WHERE phrase='p1'\")\" = '$live_db' ]"
  check "[$name] live uploads untouched" "[ \"\$(tree_sum '$DEPLOY_DIR/data/uploads')\" = \"\$live_up\" ]"
  check "[$name] stack brought back up" "tail -n1 '$STUB_LOG' | grep -q 'compose.* up -d'"
  check "[$name] no tmp/old dirs left" "[ ! -e '$DEPLOY_DIR/data/uploads.restore-tmp' ] && [ ! -e '$DEPLOY_DIR/data/uploads.pre-restore' ] && [ ! -e '$DEPLOY_DIR/data/husika.db.restore-tmp' ]"
  check "[$name] no partial safety copy left" "[ \$(count '$(B)'/pre-restore_*.partial) = 0 ]"
  [ "$name" = safety ] && check "[safety] failed safety copy not kept as a pre-restore_*" "[ \$(count '$(B)'/pre-restore_*) = $n_pre ]"
done

echo "== 5b. DB swap fails after uploads were swapped -> uploads rolled back"
live_up=$(tree_sum "$DEPLOY_DIR/data/uploads"); : > "$STUB_LOG"; next_second
FAIL_MV='*husika.db.restore-tmp' restore "$db2" > out5b.txt 2>&1; rc=$?
check "exits non-zero via abort" "[ $rc != 0 ] && grep -q aborting out5b.txt"
check "live uploads rolled back" "[ \"\$(tree_sum '$DEPLOY_DIR/data/uploads')\" = \"\$live_up\" ]"
check "stack brought back up" "tail -n1 '$STUB_LOG' | grep -q 'compose.* up -d'"
check "no uploads.pre-restore left" "[ ! -e '$DEPLOY_DIR/data/uploads.pre-restore' ]"

echo "== 5c. leftover uploads.pre-restore blocks restore before downtime"
mkdir "$DEPLOY_DIR/data/uploads.pre-restore"; : > "$STUB_LOG"
restore "$db2" > out5c.txt 2>&1; rc=$?
check "refuses, no docker down" "[ $rc != 0 ] && ! grep -q down '$STUB_LOG'"
echo keep > "$DEPLOY_DIR/data/uploads.pre-restore/only_copy.wav"; next_second
restore "$(B)/husika_20200101_000000.db" > out5c2.txt 2>&1; rc=$?
check "DB-only restore leaves a leftover uploads.pre-restore alone" "[ $rc = 0 ] && [ -f '$DEPLOY_DIR/data/uploads.pre-restore/only_copy.wav' ]"
rm -rf "$DEPLOY_DIR/data/uploads.pre-restore"

echo "== 5d. interrupted restore rolls back and brings the stack up"
for case in "rsync:safety:*pre-restore_*/uploads/" "rsync:staging:*uploads.restore-tmp/" "mv:uploads-swap:*uploads.restore-tmp"; do
  tool=${case%%:*}; rest=${case#*:}; name=${rest%%:*}; pat=${rest#*:}
  sql "$DEPLOY_DIR/data/husika.db" "UPDATE ratings SET comment='live-int-$name' WHERE phrase='p1'"
  live_db=$(sql "$DEPLOY_DIR/data/husika.db" "SELECT comment FROM ratings WHERE phrase='p1'")
  live_up=$(tree_sum "$DEPLOY_DIR/data/uploads")
  : > "$STUB_LOG"; next_second
  if [ "$tool" = rsync ]; then KILL_RSYNC=$pat restore "$db2" > "out5d-$name.txt" 2>&1; rc=$?
  else KILL_MV=$pat restore "$db2" > "out5d-$name.txt" 2>&1; rc=$?; fi
  check "[$name] exits non-zero via abort" "[ $rc != 0 ] && grep -q 'interrupted' out5d-$name.txt"
  check "[$name] live DB untouched" "[ \"\$(sql '$DEPLOY_DIR/data/husika.db' \"SELECT comment FROM ratings WHERE phrase='p1'\")\" = '$live_db' ]"
  check "[$name] live uploads untouched" "[ \"\$(tree_sum '$DEPLOY_DIR/data/uploads')\" = \"\$live_up\" ]"
  check "[$name] stack brought back up" "tail -n1 '$STUB_LOG' | grep -q 'compose.* up -d'"
  check "[$name] no tmp/old/partial dirs left" "[ ! -e '$DEPLOY_DIR/data/uploads.restore-tmp' ] && [ ! -e '$DEPLOY_DIR/data/uploads.pre-restore' ] && [ ! -e '$DEPLOY_DIR/data/husika.db.restore-tmp' ] && [ \$(count '$(B)'/pre-restore_*.partial) = 0 ]"
done

echo "== 5e. interrupted right after the DB swap: restore kept, stack up"
sql "$DEPLOY_DIR/data/husika.db" "UPDATE ratings SET comment='live-int-db' WHERE phrase='p1'"
: > "$STUB_LOG"; next_second
KILL_MV='*husika.db.restore-tmp' restore "$db2" > out5e.txt 2>&1; rc=$?
check "says the restore was applied" "grep -q 'Interrupted after the restore was applied' out5e.txt"
check "DB is the restored one" "[ \"\$(sql '$DEPLOY_DIR/data/husika.db' \"SELECT comment FROM ratings WHERE phrase='p1'\")\" != 'live-int-db' ]"
check "uploads are the restored ones" "[ \"\$(tree_sum '$DEPLOY_DIR/data/uploads')\" = \"\$(tree_sum '$(B)/uploads_$ts2')\" ]"
check "stack brought back up, uploads.pre-restore cleaned" "tail -n1 '$STUB_LOG' | grep -q 'compose.* up -d' && [ ! -e '$DEPLOY_DIR/data/uploads.pre-restore' ]"

echo "== 5f. uploads rollback fails -> says so and leaves the stack down"
live_up=$(tree_sum "$DEPLOY_DIR/data/uploads"); : > "$STUB_LOG"; next_second
FAIL_MV='*@(husika.db.restore-tmp|uploads.pre-restore)' restore "$db2" > out5f.txt 2>&1; rc=$?
check "exits non-zero and says to move uploads back by hand" "[ $rc != 0 ] && grep -q 'Move them back by hand' out5f.txt && ! grep -q 'were not modified' out5f.txt"
check "stack left down" "! sed -n '/compose.* down/,\$p' '$STUB_LOG' | grep -q 'up -d'"
check "live uploads kept in uploads.pre-restore" "[ \"\$(tree_sum '$DEPLOY_DIR/data/uploads.pre-restore')\" = \"\$live_up\" ]"
rm -rf "$DEPLOY_DIR/data/uploads"; "$REAL_MV" "$DEPLOY_DIR/data/uploads.pre-restore" "$DEPLOY_DIR/data/uploads"

echo "== 5g. SSH session drops mid-restore: rollback still runs with no terminal"
# The output goes through a pipe to a reader that the mv stub kills, right
# before it sends SIGHUP, once the live uploads have been swapped out. After
# that every write fails: with SIGPIPE (output over a pipe), or with a plain
# write error when SIGPIPE is ignored (as on a hung-up terminal, EIO).
for mode in sigpipe write-error; do
  sql "$DEPLOY_DIR/data/husika.db" "UPDATE ratings SET comment='live-hup-$mode' WHERE phrase='p1'"
  live_db=$(sql "$DEPLOY_DIR/data/husika.db" "SELECT comment FROM ratings WHERE phrase='p1'")
  live_up=$(tree_sum "$DEPLOY_DIR/data/uploads")
  : > "$STUB_LOG"; rm -f "$DEPLOY_DIR/restore-interrupted.log"; next_second
  fifo=$WORK/out5g-$mode.fifo; mkfifo "$fifo"
  cat <"$fifo" >"out5g-$mode.txt" & echo $! >"$WORK/reader.pid"
  if [ "$mode" = write-error ]; then
    (trap '' PIPE
      KILL_MV='*uploads.restore-tmp' KILL_SIGNAL=HUP KILL_READER=$WORK/reader.pid \
        restore "$db2" >"$fifo" 2>&1)
  else
    KILL_MV='*uploads.restore-tmp' KILL_SIGNAL=HUP KILL_READER=$WORK/reader.pid \
      restore "$db2" >"$fifo" 2>&1
  fi
  rm -f "$fifo"
  check "[$mode] stack brought back up" "tail -n1 '$STUB_LOG' | grep -q 'compose.* up -d'"
  check "[$mode] live uploads rolled back" "[ \"\$(tree_sum '$DEPLOY_DIR/data/uploads')\" = \"\$live_up\" ]"
  check "[$mode] live DB untouched" "[ \"\$(sql '$DEPLOY_DIR/data/husika.db' \"SELECT comment FROM ratings WHERE phrase='p1'\")\" = '$live_db' ]"
  check "[$mode] no tmp/old dirs left" "[ ! -e '$DEPLOY_DIR/data/uploads.restore-tmp' ] && [ ! -e '$DEPLOY_DIR/data/uploads.pre-restore' ] && [ ! -e '$DEPLOY_DIR/data/husika.db.restore-tmp' ]"
  check "[$mode] what happened is in restore-interrupted.log" "grep -q 'session dropped' '$DEPLOY_DIR/restore-interrupted.log' && grep -q 'aborting' '$DEPLOY_DIR/restore-interrupted.log'"
done

echo "== 6. pruning"
old=200001010000
cp "$db1" "$(B)/husika_20000101_000000.db"
touch -t $old "$(B)/husika_20000101_000000.db"
mkdir -p "$(B)/uploads_20000101_000000" "$(B)/uploads_20000102_000000.partial"; touch -t $old "$(B)/uploads_20000101_000000"
# Make every pre-restore old, and add an even older one.
mkdir -p "$(B)/pre-restore_19990101_000000"
for d in "$(B)"/pre-restore_*; do touch -t $old "$d"; done
newest_safety=$(last "$(B)"/pre-restore_*)
next_second
backup > out6.txt 2>&1; rc=$?
check "backup exit 0" "[ $rc = 0 ]"
check "old DB pruned" "[ ! -e '$(B)/husika_20000101_000000.db' ]"
check "old uploads snapshot pruned" "[ ! -e '$(B)/uploads_20000101_000000' ]"
check "stale .partial removed" "[ ! -e '$(B)/uploads_20000102_000000.partial' ]"
check "recent pairs kept" "[ -f '$db1' ] && [ -d '$(B)/uploads_$ts1' ] && [ -d '$(B)/uploads_$ts2' ]"
check "old pre-restore pruned" "[ ! -e '$(B)/pre-restore_19990101_000000' ]"
check "newest pre-restore kept although old" "[ -d '$newest_safety' ] && [ \$(count '$(B)'/pre-restore_*) = 1 ]"
check "kept snapshots still complete after older ones were rm -rf'd" "[ \"\$(cat '$(B)/uploads_$ts2/audio_1.wav')\" = one ]"

echo "== 7. uploads snapshot fails during backup"
mkdir -p "$(B)/pre-restore_19980101_000000"; touch -t $old "$(B)/pre-restore_19980101_000000"
n_db=$(count "$(B)"/husika_*.db); next_second
FAIL_RSYNC='*.partial/' backup > out7.txt 2>&1; rc=$?
check "backup exits non-zero" "[ $rc != 0 ]"
check "DB backup kept" "[ \$(count '$(B)'/husika_*.db) = $((n_db+1)) ]"
check "no partial left" "! ls -d '$(B)'/*.partial 2>/dev/null"
check "pruning still ran" "[ ! -e '$(B)/pre-restore_19980101_000000' ]"
check "log says the uploads snapshot failed" "grep -q 'uploads snapshot failed' out7.txt"

echo "== 7b. failed snapshots never prune the last good pair"
# Every snapshot and DB is now old, and tonight's snapshot fails again.
for f in "$(B)"/husika_*.db "$(B)"/uploads_*; do touch -t $old "$f"; done
good=$(last "$(B)"/uploads_*); good_ts=${good##*/uploads_}; next_second
FAIL_RSYNC='*.partial/' backup > out7b.txt 2>&1; rc=$?
check "exits non-zero" "[ $rc != 0 ]"
check "newest snapshot and its DB kept although old" "[ -d '$good' ] && [ -f '$(B)/husika_$good_ts.db' ]"
check "other old pairs pruned" "[ \$(count '$(B)'/uploads_*) = 1 ] && [ \$(count '$(B)'/husika_*.db) = 2 ]"

echo "== 8. no uploads dir yet -> empty snapshot"
rm -rf "$DEPLOY_DIR/data/uploads"; next_second
backup > out8.txt 2>&1; rc=$?
dbn=$(last "$(B)"/husika_*.db); tsn=${dbn##*/husika_}; tsn=${tsn%.db}
check "exit 0, empty snapshot" "[ $rc = 0 ] && [ -d '$(B)/uploads_$tsn' ] && [ -z \"\$(ls -A '$(B)/uploads_$tsn')\" ]"
check "live uploads dir not created by backup" "[ ! -e '$DEPLOY_DIR/data/uploads' ]"

echo "== 9. check_uploads.py standalone on live WAL DB"
python3 "$SCRIPTS/check_uploads.py" "$DEPLOY_DIR/data/husika.db" > out9.txt 2>&1; rc=$?
rm -f "$DEPLOY_DIR/data/husika.db-wal" "$DEPLOY_DIR/data/husika.db-shm"
python3 "$SCRIPTS/check_uploads.py" "$DEPLOY_DIR/data/husika.db" > out9.txt 2>&1; rc=$?
check "exit 1 and lists missing" "[ $rc = 1 ] && grep -q MISSING out9.txt"
check "did not create WAL sidecars" "[ ! -e '$DEPLOY_DIR/data/husika.db-wal' ]"
python3 "$SCRIPTS/check_uploads.py" /nonexistent.db > /dev/null 2>&1; rc=$?
check "missing DB -> exit 2" "[ $rc = 2 ]"

echo "== 10. off-server copy + health pings on success"
new_deploy
echo one > "$DEPLOY_DIR/data/uploads/audio_9.wav"
backup > out10.txt 2>&1; rc=$?
db=$(last "$(B)"/husika_*.db); ts=${db##*/husika_}; ts=${ts%.db}
check "backup exit 0" "[ $rc = 0 ]"
check "DB copied to remote db/" "cmp -s '$db' '$(R)/db/husika_$ts.db'"
check "uploads in remote pool" "[ -f '$(R)/uploads/audio_9.wav' ] && [ -f '$(R)/uploads/audio_1.wav' ]"
check "manifest lists the snapshot" "[ \"\$(cat '$(R)/manifests/uploads_$ts.txt')\" = \"\$(printf 'audio_1.wav\naudio_2.wav\naudio_9.wav')\" ]"
check "DB uploaded after uploads and manifest" "grep -E '^rclone copy(to)? ' '$STUB_LOG' | tail -n1 | grep -q 'db/husika_$ts.db'"
check "pinged start then success" "[ \"\$(pings)\" = 'start ok' ]"
check "log says off-server copy saved" "grep -q 'Off-server copy saved' out10.txt"
check "no secrets in log output" "no_secrets out10.txt"
check "ping URL not on any command line" "no_secrets '$STUB_LOG'"
check "no temp manifest left" "[ -z \"\$(find '${TMPDIR:-/tmp}' -maxdepth 1 -newer '$db' -name 'tmp.*' -type f -exec grep -l audio_9.wav {} + 2>/dev/null)\" ]"

echo "== 11. failed upload: alert, local kept up to BACKUP_MAX_KEEP_DAYS, non-zero"
days_ago() { python3 -c 'import datetime, sys
print((datetime.datetime.now() - datetime.timedelta(days=int(sys.argv[1]))).strftime("%Y%m%d%H%M"))' "$1"; }
# Past BACKUP_KEEP_DAYS (7) but within BACKUP_MAX_KEEP_DAYS (30), and past both.
cp "$db" "$(B)/husika_20000102_000000.db"; touch -t "$(days_ago 10)" "$(B)/husika_20000102_000000.db"
cp "$db" "$(B)/husika_20000101_000000.db"; touch -t 200001010000 "$(B)/husika_20000101_000000.db"
before=$(last "$(B)"/husika_*.db); : > "$CURL_LOG"; next_second
FAIL_RCLONE='*/db/husika_*' backup > out11.txt 2>&1; rc=$?
dbf=$(last "$(B)"/husika_*.db); tsf=${dbf##*/husika_}; tsf=${tsf%.db}
check "exits non-zero" "[ $rc != 0 ]"
check "local DB backup kept" "[ '$dbf' != '$before' ] && [ -d '$(B)/uploads_$tsf' ]"
check "backup past KEEP but within MAX_KEEP days kept" "[ -f '$(B)/husika_20000102_000000.db' ]"
check "backup past BACKUP_MAX_KEEP_DAYS pruned (disk can't fill)" "[ ! -e '$(B)/husika_20000101_000000.db' ]"
check "DB not on the remote" "[ ! -e '$(R)/db/husika_$tsf.db' ]"
check "log explains" "grep -q 'off-server copy failed' out11.txt && grep -q 'kept for up to 30 days' out11.txt"
check "pinged start then fail" "[ \"\$(pings)\" = 'start fail' ]"
check "alert names the step and the hard limit" "grep -q 'step: offsite-upload' '$CURL_LOG' && grep -q 'at most 30 days' '$CURL_LOG'"
rm -f "$(B)/husika_20000102_000000.db"
cut -f2 "$CURL_LOG" > bodies11.txt
check "alert body has no secrets, remote, paths or URLs" "no_secrets bodies11.txt && ! grep -qE 'husika-minio|husika-backups|$DEPLOY_DIR|https?:' bodies11.txt"
check "no secrets in log output" "no_secrets out11.txt"
rm -f "$(B)/husika_20000101_000000.db"

echo "== 11b. uploads snapshot fails: DB still goes off the server"
: > "$CURL_LOG"; next_second
FAIL_RSYNC='*.partial/' backup > out11b.txt 2>&1; rc=$?
dbs=$(last "$(B)"/husika_*.db); tss=${dbs##*/husika_}; tss=${tss%.db}
check "exits non-zero" "[ $rc != 0 ]"
check "DB on the remote, no manifest" "[ -f '$(R)/db/husika_$tss.db' ] && [ ! -e '$(R)/manifests/uploads_$tss.txt' ]"
check "fail alert names the step" "grep -q 'step: uploads-snapshot' '$CURL_LOG'"

echo "== 12. missing or bad config: clear error, local kept, no crash"
for c in "no-remote:unset_env OFFSITE_REMOTE:OFFSITE_REMOTE is not set" \
         "no-rclone-conf:set_env RCLONE_CONFIG $DEPLOY_DIR/missing.conf:rclone config not found" \
         "unknown-remote:set_env OFFSITE_REMOTE other:bucket:remote 'other' is not defined" \
         "inline-remote:set_env OFFSITE_REMOTE :s3,access_key_id=X:bucket:not an inline" \
         "short-retention:set_env OFFSITE_KEEP_DAYS 3:shorter than BACKUP_KEEP_DAYS" \
         "bad-retention:set_env OFFSITE_KEEP_DAYS 2w:whole number of days"; do
  name=${c%%:*}; rest=${c#*:}; edit=${rest%:*}; msg=${rest##*:}
  new_deploy; $edit
  backup > "out12-$name.txt" 2>&1; rc=$?
  check "[$name] exit 1 with clear error" "[ $rc = 1 ] && grep -qF \"$msg\" out12-$name.txt"
  check "[$name] local backup kept" "[ \$(count '$(B)'/husika_*.db) = 1 ]"
  check "[$name] no shell error" "! grep -qE 'unbound variable|syntax error|command not found|line [0-9]+:' out12-$name.txt"
  check "[$name] fail ping sent" "[ \"\$(pings)\" = 'start fail' ]"
done
new_deploy; unset_env HEALTHCHECK_URL
backup > out12h.txt 2>&1; rc=$?
check "[no-healthcheck] backup still succeeds, warns, no pings" "[ $rc = 0 ] && grep -q 'HEALTHCHECK_URL is not set' out12h.txt && [ ! -s '$CURL_LOG' ]"
new_deploy; chmod 644 "$DEPLOY_DIR/rclone.conf"
backup > out12p.txt 2>&1; rc=$?
check "[readable rclone.conf] warns, still succeeds" "[ $rc = 0 ] && grep -q 'readable by others' out12p.txt"

echo "== 13. failed health ping does not fail the backup"
new_deploy
FAIL_CURL=1 backup > out13.txt 2>&1; rc=$?
check "exit 0 with warning" "[ $rc = 0 ] && grep -q 'health check ping (/start) failed' out13.txt"
check "no secrets in warning" "no_secrets out13.txt"

echo "== 14. off-server retention"
db=$(last "$(B)"/husika_*.db); ts=${db##*/husika_}; ts=${ts%.db}
cp "$db" "$(R)/db/husika_20000101_000000.db"; touch -t 200001010000 "$(R)/db/husika_20000101_000000.db"
echo x > "$(R)/manifests/uploads_20000101_000000.txt"; touch -t 200001010000 "$(R)/manifests/uploads_20000101_000000.txt"
touch -t 200001010000 "$(R)/uploads/audio_1.wav"
next_second; backup > out14.txt 2>&1; rc=$?
check "backup exit 0" "[ $rc = 0 ]"
check "old remote DB and manifest pruned" "[ ! -e '$(R)/db/husika_20000101_000000.db' ] && [ ! -e '$(R)/manifests/uploads_20000101_000000.txt' ]"
check "recent remote DB kept" "[ -f '$(R)/db/husika_$ts.db' ]"
check "uploads pool not pruned" "[ -f '$(R)/uploads/audio_1.wav' ]"
: > "$CURL_LOG"; next_second
FAIL_RCLONE='--min-age' backup > out14b.txt 2>&1; rc=$?
check "failed remote prune -> non-zero + fail ping" "[ $rc != 0 ] && grep -q 'step: offsite-prune' '$CURL_LOG'"

echo "== 15. restore from the off-server copy"
new_deploy
backup > out15a.txt 2>&1
db=$(last "$(B)"/husika_*.db); ts=${db##*/husika_}; ts=${ts%.db}
want_up=$(tree_sum "$(B)/uploads_$ts")
want_rating=$(sql "$DEPLOY_DIR/data/husika.db" "SELECT rating FROM ratings WHERE phrase='p1'")
restore --from-offsite > out15l.txt 2>&1; rc=$?
check "listing shows +uploads" "[ $rc = 1 ] && grep -q 'husika_$ts.db  +uploads' out15l.txt"
# Lose the server's local backups and change the live data.
rm -rf "$(B)"; mkdir -p "$(B)"
sql "$DEPLOY_DIR/data/husika.db" "UPDATE ratings SET rating=1 WHERE phrase='p1'"
rm "$DEPLOY_DIR/data/uploads/audio_2.wav"
live_up=$(tree_sum "$DEPLOY_DIR/data/uploads")
: > "$STUB_LOG"
restore --dry-run --from-offsite "husika_$ts.db" > out15d.txt 2>&1; rc=$?
check "dry run exit 0" "[ $rc = 0 ] && grep -q 'Nothing live was changed' out15d.txt"
check "dry run: no downtime, live untouched" "! grep -q 'compose' '$STUB_LOG' && [ \"\$(tree_sum '$DEPLOY_DIR/data/uploads')\" = \"\$live_up\" ]"
fetched=$(last "$(B)"/offsite-restore_*)
check "dry run: snapshot rebuilt exactly" "[ \"\$(tree_sum '$fetched/uploads_$ts')\" = \"\$want_up\" ]"
next_second
restore --from-offsite "husika_$ts.db" > out15r.txt 2>&1; rc=$?
check "restore exit 0" "[ $rc = 0 ]"
check "DB restored" "[ \"\$(sql '$DEPLOY_DIR/data/husika.db' \"SELECT rating FROM ratings WHERE phrase='p1'\")\" = '$want_rating' ]"
check "uploads restored" "[ \"\$(tree_sum '$DEPLOY_DIR/data/uploads')\" = \"\$want_up\" ]"
check "safety copy made" "[ -f \"\$(last '$(B)'/pre-restore_*)/husika.db\" ]"
check "no secrets in restore output" "no_secrets out15r.txt && no_secrets out15d.txt"
rm "$(R)/uploads/audio_1.wav"; : > "$STUB_LOG"; next_second
restore --from-offsite "husika_$ts.db" > out15m.txt 2>&1; rc=$?
check "missing pool file: error before any downtime" "[ $rc = 1 ] && grep -q 'missing off the server: uploads/audio_1.wav' out15m.txt && ! grep -q compose '$STUB_LOG'"
check "missing pool file: partial download removed" "[ \$(count '$(B)'/offsite-restore_*) = 2 ]"
restore --from-offsite "../../etc/passwd" > out15n.txt 2>&1; rc=$?
check "bad name rejected" "[ $rc = 1 ] && grep -q 'expected a name like' out15n.txt"
unset_env OFFSITE_REMOTE
restore --from-offsite "husika_$ts.db" > out15c.txt 2>&1; rc=$?
check "missing config: clear error" "[ $rc = 1 ] && grep -q 'OFFSITE_REMOTE is not set' out15c.txt"

echo "== 16. options after the backup name; extra arguments"
new_deploy
backup > out16a.txt 2>&1
db=$(last "$(B)"/husika_*.db); ts=${db##*/husika_}; ts=${ts%.db}
: > "$STUB_LOG"
restore "$db" --dry-run > out16b.txt 2>&1; rc=$?
check "<file> --dry-run is a dry run" "[ $rc = 0 ] && grep -q 'Nothing live was changed' out16b.txt && ! grep -q compose '$STUB_LOG'"
restore --from-offsite "husika_$ts.db" --dry-run > out16c.txt 2>&1; rc=$?
check "--from-offsite <name> --dry-run is a dry run" "[ $rc = 0 ] && grep -q 'Nothing live was changed' out16c.txt && ! grep -q compose '$STUB_LOG'"
restore "$db" "$db" > out16d.txt 2>&1; rc=$?
check "two backup names: usage error, no downtime" "[ $rc = 1 ] && grep -q 'expected one backup' out16d.txt && ! grep -q compose '$STUB_LOG'"

echo "== 17. failed manifest listing aborts the off-server restore"
: > "$STUB_LOG"
FAIL_RCLONE='*/manifests' restore --from-offsite "husika_$ts.db" > out17.txt 2>&1; rc=$?
check "aborts before downtime" "[ $rc = 1 ] && grep -q 'could not list' out17.txt && ! grep -q compose '$STUB_LOG'"
check "does not fall back to a DB-only restore" "! grep -q 'only the DB will be restored' out17.txt"

echo "== 18. remote check survives a long listremotes (no SIGPIPE)"
: > "$CURL_LOG"; next_second
RCLONE_MANY_REMOTES=1 backup > out18.txt 2>&1; rc=$?
check "backup exit 0" "[ $rc = 0 ] && ! grep -q 'is not defined' out18.txt"

echo "== 19. overlapping runs wait for each other"
# Hold the lock as a running backup would, then start another run.
python3 -c 'import fcntl, sys, time
f = open(sys.argv[1], "w"); fcntl.flock(f, fcntl.LOCK_EX); time.sleep(4)' "$(B)/.backup.lock" &
holder=$!; sleep 0.5
mkdir -p "$(B)/uploads_20000103_000000.partial"
BACKUP_LOCK_WAIT=1 backup > out19a.txt 2>&1; rc=$?
check "second run gives up after BACKUP_LOCK_WAIT and alerts" "[ $rc != 0 ] && grep -q 'still holds' out19a.txt && grep -q 'step: locked' '$CURL_LOG'"
check "it did not touch the running run's .partial" "[ -d '$(B)/uploads_20000103_000000.partial' ]"
wait "$holder"; next_second
BACKUP_LOCK_WAIT=10 backup > out19b.txt 2>&1; rc=$?
check "runs normally once the lock is free" "[ $rc = 0 ]"

echo "== 20. live DB has un-checkpointed WAL writes: a failed restore keeps them"
new_deploy
backup > out20a.txt 2>&1
db=$(last "$(B)"/husika_*.db)
# wal_row: write a rating that only lives in the -wal (no checkpoint, process
# exits without closing), as after an unclean app shutdown.
wal_row() {
  python3 -c 'import os, sqlite3, sys
c = sqlite3.connect(sys.argv[1]); c.execute("PRAGMA wal_autocheckpoint=0")
c.execute("INSERT INTO ratings VALUES (?,?,?,5,?,?,NULL)", ("wal", "toq", sys.argv[2], "", "tw")); c.commit()
os._exit(0)' "$DEPLOY_DIR/data/husika.db" "$1"
}
# has_row <phrase>: read through the WAL without checkpointing it (a read-only
# connection can't checkpoint, so the -wal stays as it is).
has_row() {
  [ "$(python3 -c 'import sqlite3, sys
c = sqlite3.connect("file:" + sys.argv[1] + "?mode=ro", uri=True)
print(c.execute("SELECT count(*) FROM ratings WHERE phrase=?", (sys.argv[2],)).fetchone()[0])' "$DEPLOY_DIR/data/husika.db" "$1")" = 1 ]
}
# in_db_file <phrase>: is the row in the main DB file alone, ignoring the WAL?
in_db_file() {
  [ "$(python3 -c 'import sqlite3, sys
c = sqlite3.connect("file:" + sys.argv[1] + "?immutable=1", uri=True)
print(c.execute("SELECT count(*) FROM ratings WHERE phrase=?", (sys.argv[2],)).fetchone()[0])' "$DEPLOY_DIR/data/husika.db" "$1")" = 1 ]
}
wal_row w1
check "setup: row is only in the -wal" "[ -s '$DEPLOY_DIR/data/husika.db-wal' ] && has_row w1 && ! in_db_file w1"
: > "$STUB_LOG"; next_second
FAIL_MV='*husika.db.restore-tmp' restore "$db" > out20b.txt 2>&1; rc=$?
check "DB swap fails: aborts" "[ $rc != 0 ] && grep -q 'were not modified' out20b.txt"
check "DB swap fails: WAL-only row still in the live DB" "has_row w1 && ! in_db_file w1"
check "DB swap fails: no *.restore-old left, stack up" "[ \$(count '$DEPLOY_DIR'/data/*.restore-old) = 0 ] && tail -n1 '$STUB_LOG' | grep -q 'compose.* up -d'"
wal_row w2; : > "$STUB_LOG"; next_second
KILL_MV='*husika.db-wal' restore "$db" > out20c.txt 2>&1; rc=$?
check "interrupted after the WAL was set aside: rolled back" "[ $rc != 0 ] && grep -q interrupted out20c.txt && has_row w1 && has_row w2"
check "interrupted: no *.restore-old left" "[ \$(count '$DEPLOY_DIR'/data/*.restore-old) = 0 ]"
wal_row w3; : > "$STUB_LOG"; next_second
FAIL_MV='*@(husika.db.restore-tmp|husika.db-wal.restore-old)' restore "$db" > out20d.txt 2>&1; rc=$?
check "WAL can't be put back: says so, stack left down" "[ $rc != 0 ] && grep -q 'move them back' out20d.txt && ! grep -q 'were not modified' out20d.txt && ! sed -n '/compose.* down/,\$p' '$STUB_LOG' | grep -q 'up -d'"
check "WAL can't be put back: kept in husika.db-wal.restore-old" "[ -s '$DEPLOY_DIR/data/husika.db-wal.restore-old' ]"
: > "$STUB_LOG"
restore "$db" > out20e.txt 2>&1; rc=$?
check "leftover *.restore-old blocks the next restore before downtime" "[ $rc != 0 ] && grep -q 'restore-old exists' out20e.txt && ! grep -q compose '$STUB_LOG'"
"$REAL_MV" "$DEPLOY_DIR/data/husika.db-wal.restore-old" "$DEPLOY_DIR/data/husika.db-wal"
[ -e "$DEPLOY_DIR/data/husika.db-shm.restore-old" ] && "$REAL_MV" "$DEPLOY_DIR/data/husika.db-shm.restore-old" "$DEPLOY_DIR/data/husika.db-shm"
check "setup: rows back after moving the WAL back by hand" "has_row w3"
: > "$STUB_LOG"; next_second
restore "$db" > out20f.txt 2>&1; rc=$?
safety=$(last "$(B)"/pre-restore_*)
check "successful restore: old WAL not replayed onto the restored DB" "[ $rc = 0 ] && ! has_row w1 && ! has_row w3"
check "successful restore: no *.restore-old left" "[ \$(count '$DEPLOY_DIR'/data/*.restore-old) = 0 ]"
check "successful restore: safety copy has the old WAL" "[ -s '$safety/husika.db-wal' ]"
safety_sum=$(tree_sum "$safety")
: > "$STUB_LOG"; next_second
restore "$safety/husika.db" > out20g.txt 2>&1; rc=$?
check "undo from the safety copy: WAL merged in" "[ $rc = 0 ] && grep -q 'Merged .*husika.db-wal' out20g.txt"
check "undo: the WAL-only rows are back in the live DB" "has_row w1 && has_row w2 && has_row w3"
check "undo: the rows are in the DB file itself, no -wal needed" "in_db_file w1 && in_db_file w3"
check "undo: the safety copy is left exactly as it was" "[ \"\$(tree_sum '$safety')\" = \"\$safety_sum\" ]"

echo
echo "PASSED $PASS  FAILED $FAIL"
if [ "$FAIL" = 0 ]; then
  rm -rf "$WORK"
  exit 0
fi
echo "Work dir kept for inspection: $WORK"
exit 1
