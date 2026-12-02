#!/bin/sh
# Name: Fix Stuck Local Books
# Author: Recovery Helper

LOG="/mnt/us/fix_stuck_log.txt"
BAK="/mnt/us/cc_db_backup_latest.db"
DB="/var/local/cc.db"
UUID_LIST="/tmp/fix_stuck_uuids.txt"
SQL_FILE="/tmp/fix_stuck_uuids.sql"

rm -f "$UUID_LIST" "$SQL_FILE" /tmp/do_fix_stuck.sh

{
  echo "=== FIX STUCK LOCAL BOOKS: $(date) ==="

  if [ ! -f "$DB" ]; then
    echo "ERROR: $DB not found."
    exit 1
  fi

  DBOK_VAL=$(sqlite3 -cmd ".timeout 10000" "$DB" "SELECT x_ok FROM DBOK;" 2>&1)
  if [ "$DBOK_VAL" != "1" ]; then
    echo "ERROR: DBOK check failed ($DBOK_VAL). Aborting."
    exit 1
  fi

  FREE_KB=$(df -k /mnt/us | awk 'NR==2 {print $4}')
  echo "Userstore free KB: $FREE_KB"
  if [ -n "$FREE_KB" ] && [ "$FREE_KB" -lt 10240 ]; then
    echo "ERROR: Not enough free space on /mnt/us (<10MB) for safe backup. Aborting."
    exit 1
  fi

  CANDIDATES="/tmp/fix_stuck_candidates.txt"
  sqlite3 -separator '|' -cmd ".timeout 10000" "$DB" \
    "SELECT p_uuid || '|' || COALESCE(p_cdeKey,'') || '|' || COALESCE(p_diskUsage,0) || '|' || p_location FROM Entries WHERE p_isDownloading = 1 AND p_isArchived = 0 AND length(p_location) > 0;" \
    > "$CANDIDATES" 2>&1

  UNLOCK_CNT=0
  SKIP_CNT=0
  : > "$UUID_LIST"

  while IFS='|' read -r uuid cdekey expected_size loc; do
    [ -z "$uuid" ] && continue

    # Strict UUID sanity check
    case "$uuid" in
      *[!0-9a-fA-F-]*)
        echo "SKIP invalid uuid: $uuid"
        SKIP_CNT=$((SKIP_CNT + 1))
        continue
        ;;
    esac

    # Must exist as a non-empty regular file on disk
    if [ ! -f "$loc" ] || [ ! -s "$loc" ]; then
      echo "SKIP missing/empty file (let push/download handle it): $uuid | $loc"
      SKIP_CNT=$((SKIP_CNT + 1))
      continue
    fi

    ACTUAL_SIZE=$(wc -c < "$loc" | tr -d ' ')

    # Verify size matches cc.db p_diskUsage if recorded
    if [ "$expected_size" -gt 0 ] 2>/dev/null; then
      if [ "$ACTUAL_SIZE" -ne "$expected_size" ] 2>/dev/null; then
        echo "SKIP size mismatch vs cc.db ($ACTUAL_SIZE != $expected_size): $uuid | $loc"
        SKIP_CNT=$((SKIP_CNT + 1))
        continue
      fi
    fi

    # If a freshly fetched .mf manifest exists, verify MAIN_BASE size also matches
    SDR_DIR="${loc%.*}.sdr"
    MF_FILE="$SDR_DIR/$cdekey.mf"
    if [ -n "$cdekey" ] && [ -f "$MF_FILE" ]; then
      MF_SIZE=$(sed -n 's/.*"size":\([0-9][0-9]*\),"type":"KINDLE_MAIN_BASE".*/\1/p' "$MF_FILE" | head -n 1)
      if [ -n "$MF_SIZE" ] && [ "$ACTUAL_SIZE" -ne "$MF_SIZE" ] 2>/dev/null; then
        echo "SKIP cloud .mf size changed ($ACTUAL_SIZE != $MF_SIZE): $uuid | $loc"
        SKIP_CNT=$((SKIP_CNT + 1))
        continue
      fi
    fi

    echo "QUEUE_UNLOCK: $uuid | bytes=$ACTUAL_SIZE | $loc"
    echo "$uuid" >> "$UUID_LIST"
    UNLOCK_CNT=$((UNLOCK_CNT + 1))
  done < "$CANDIDATES"

  echo "Summary: to_unlock=$UNLOCK_CNT skipped=$SKIP_CNT"

  if [ "$UNLOCK_CNT" -eq 0 ]; then
    echo "Nothing to unlock. Exiting without reboot."
    sync
    exit 0
  fi

  sqlite3 -cmd ".timeout 10000" "$DB" ".backup '$BAK'"
  if [ ! -s "$BAK" ]; then
    echo "ERROR: Backup failed ($BAK). Aborting."
    sync
    exit 1
  fi
  echo "Backup saved: $BAK"

  {
    echo "BEGIN IMMEDIATE;"
    while IFS= read -r u; do
      [ -z "$u" ] && continue
      echo "UPDATE Entries SET p_isDownloading = NULL WHERE p_uuid = '$u' AND p_isDownloading = 1 AND p_isArchived = 0;"
    done < "$UUID_LIST"
    echo "COMMIT;"
  } > "$SQL_FILE"

  cat << 'EOF' > /tmp/do_fix_stuck.sh
#!/bin/sh
trap '' HUP TERM INT
LOG="/mnt/us/fix_stuck_log.txt"
DB="/var/local/cc.db"
SQL_FILE="/tmp/fix_stuck_uuids.sql"
{
  sleep 2
  echo "Stopping UI/download services..."
  stop kppmainapp 2>&1 || true
  stop framework 2>&1 || true
  stop scanner 2>&1 || true
  stop tmd 2>&1 || true
  stop todo 2>&1 || true
  sleep 3

  sqlite3 -cmd ".timeout 10000" "$DB" < "$SQL_FILE"
  RC=$?
  REM=$(sqlite3 -cmd ".timeout 10000" "$DB" "SELECT COUNT(*) FROM Entries WHERE p_isDownloading = 1;")
  DBOK2=$(sqlite3 -cmd ".timeout 10000" "$DB" "SELECT x_ok FROM DBOK;")
  echo "Update exit=$RC remaining_p_isDownloading_1=$REM DBOK=$DBOK2"
  echo "Syncing and rebooting at $(date)..."
} >> "$LOG" 2>&1

sync
sync
sleep 1
/sbin/reboot || reboot
EOF

  chmod 755 /tmp/do_fix_stuck.sh
  echo "Unlocking $UNLOCK_CNT local books and rebooting..."
  nohup /tmp/do_fix_stuck.sh >/dev/null 2>&1 </dev/null &
} > "$LOG" 2>&1

if [ -f /tmp/do_fix_stuck.sh ]; then
  echo "Unlocking local stuck books and rebooting in ~5s..."
  sleep 3
else
  echo "No intact stuck local books found (see /mnt/us/fix_stuck_log.txt)."
  sleep 2
fi
