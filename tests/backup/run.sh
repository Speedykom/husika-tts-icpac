#!/bin/bash
# End-to-end tests for scripts/backup.sh and scripts/restore.sh (HT-67, HT-80).
#
# Each run builds a scratch DEPLOY_DIR (data/husika.db in WAL mode, data/uploads,
# a .env with JSON/spaces/$ values) and runs the real scripts with the stubs in
# tests/backup/stubs first on PATH: docker (exec runs the SQLite backup on the
# host; compose/inspect are logged), rsync and mv (fail on demand via FAIL_RSYNC
# / FAIL_MV globs) and sleep (skips restore.sh's waits).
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
  export DEPLOY_DIR STUB_LOG
  DEPLOY_DIR=$(mktemp -d "$WORK/deploy.XXXX")
  STUB_LOG=$DEPLOY_DIR/stub.log
  : >"$STUB_LOG"
  mkdir -p "$DEPLOY_DIR/data/uploads"
  # shellcheck disable=SC2016  # the literal $ is part of the test value
  printf 'CONTAINER=husika-app-1\nBACKUP_KEEP_DAYS=7\nTOPOSA_MODELS={"a":"b c $x"}\n' >"$DEPLOY_DIR/.env"
  touch "$DEPLOY_DIR/docker-compose.yml"
  sql "$DEPLOY_DIR/data/husika.db" "PRAGMA journal_mode=WAL" >/dev/null
  sql "$DEPLOY_DIR/data/husika.db" "CREATE TABLE ratings (reviewer TEXT, language TEXT, phrase TEXT, rating INTEGER, comment TEXT, timestamp TEXT, audio_file TEXT)"
  echo one >"$DEPLOY_DIR/data/uploads/audio_1.wav"
  echo two >"$DEPLOY_DIR/data/uploads/audio_2.wav"
  sql "$DEPLOY_DIR/data/husika.db" "INSERT INTO ratings VALUES ('ann','toq','p1',5,'','t1','uploads/audio_1.wav'),('ann','toq','p2',4,'','t2','uploads/audio_2.wav'),('bob','toq','p3',3,'','t3',NULL)"
}
backup() { PATH="$STUBS:$PATH" "$SCRIPTS/backup.sh"; }
restore() { PATH="$STUBS:$PATH" "$SCRIPTS/restore.sh" "$@"; }
B() { echo "$DEPLOY_DIR/backups"; }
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
check "says the run has no uploads snapshot" "grep -q 'no uploads snapshot' out7.txt"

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

echo
echo "PASSED $PASS  FAILED $FAIL"
if [ "$FAIL" = 0 ]; then
  rm -rf "$WORK"
  exit 0
fi
echo "Work dir kept for inspection: $WORK"
exit 1
