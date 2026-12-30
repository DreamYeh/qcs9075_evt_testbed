#!/usr/bin/env bash
set -euo pipefail

MOUNT_DIR="/mnt/usb"
DEV_PATH=""
SIZE_MB=256
LOOPS=2
DO_REMOUNT=0
LOG_DIR="${HOME}/i280_io_testbed/logs/usb_adhoc"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mount) MOUNT_DIR="$2"; shift 2 ;;
    --dev) DEV_PATH="$2"; shift 2 ;;
    --size-mb) SIZE_MB="$2"; shift 2 ;;
    --loops) LOOPS="$2"; shift 2 ;;
    --remount) DO_REMOUNT=1; shift 1 ;;
    --log-dir) LOG_DIR="$2"; shift 2 ;;
    *) echo "Unknown option: $1"; exit 2 ;;
  esac
done

mkdir -p "$LOG_DIR"
SUMMARY_LOG="$LOG_DIR/summary.log"
IO_LOG="$LOG_DIR/write_read.log"
DMESG_BEFORE="$LOG_DIR/dmesg_before.txt"
DMESG_AFTER="$LOG_DIR/dmesg_after.txt"
DMESG_DELTA="$LOG_DIR/dmesg_delta.log"

log_msg() { echo "[$(date '+%F %T')] $*" | tee -a "$SUMMARY_LOG"; }

if [[ -z "$DEV_PATH" ]] && mountpoint -q "$MOUNT_DIR"; then
  DEV_PATH="$(findmnt -n -o SOURCE "$MOUNT_DIR" || true)"
fi
if ! mountpoint -q "$MOUNT_DIR"; then
  log_msg "ERROR: $MOUNT_DIR is not mounted."
  exit 2
fi

(sudo -n dmesg -T 2>/dev/null || dmesg -T 2>/dev/null || true) > "$DMESG_BEFORE"
TS="$(date +%Y%m%d_%H%M%S)"
TEST_SUBDIR="$MOUNT_DIR/.i280_usb_stress_${TS}"
mkdir -p "$TEST_SUBDIR"
trap 'rm -rf "$TEST_SUBDIR" 2>/dev/null || true; sync || true' EXIT

FAIL_COUNT=0
for i in $(seq 1 "$LOOPS"); do
  SRC_FILE="$TEST_SUBDIR/src_${i}.bin"
  DST_FILE="$TEST_SUBDIR/dst_${i}.bin"
  if ! dd if=/dev/urandom of="$SRC_FILE" bs=1M count="$SIZE_MB" conv=fsync status=none 2>>"$IO_LOG"; then
    log_msg "FAIL: Loop $i write failed"; FAIL_COUNT=$((FAIL_COUNT + 1)); continue
  fi
  sync
  SRC_SHA="$(sha256sum "$SRC_FILE" | awk '{print $1}')"
  cp "$SRC_FILE" "$DST_FILE"; sync
  DST_SHA="$(sha256sum "$DST_FILE" | awk '{print $1}')"
  if [[ "$SRC_SHA" != "$DST_SHA" ]]; then
    log_msg "FAIL: Loop $i SHA-256 mismatch"; FAIL_COUNT=$((FAIL_COUNT + 1))
  else
    log_msg "PASS: Loop $i sha256=${SRC_SHA:0:12}"
  fi
  rm -f "$SRC_FILE" "$DST_FILE"; sync
  if [[ "$DO_REMOUNT" -eq 1 && -n "$DEV_PATH" ]]; then
    rmdir "$TEST_SUBDIR" 2>/dev/null || true
    if sudo -n umount "$MOUNT_DIR" && sudo -n mount "$DEV_PATH" "$MOUNT_DIR"; then
      mkdir -p "$TEST_SUBDIR"
    else
      log_msg "FAIL: Loop $i remount failed"; FAIL_COUNT=$((FAIL_COUNT + 1)); break
    fi
  fi
done

(sudo -n dmesg -T 2>/dev/null || dmesg -T 2>/dev/null || true) > "$DMESG_AFTER"
diff -u "$DMESG_BEFORE" "$DMESG_AFTER" | awk '/^\+[^+]/{print}' > "$DMESG_DELTA" || true
ERR_HITS=$(awk 'BEGIN{c=0} tolower($0) ~ /i\/o error|buffer i\/o|timed out|reset high-speed|fat-fs.*error|corrupt/{c++} END{print c}' "$DMESG_DELTA")
log_msg "DMESG_DELTA_ERR_HITS=$ERR_HITS"
[[ "$FAIL_COUNT" -eq 0 && "$ERR_HITS" -eq 0 ]] && exit 0 || exit 1