#!/usr/bin/env bash
set -euo pipefail

MOUNT_DIR="/mnt/usb"
DEV_PATH=""
SIZE_MB=256
LOOPS=2
DO_REMOUNT=0
LOG_DIR="${HOME}/i280_io_testbed/logs/usb_adhoc"

usage() {
  echo "Usage: $0 [--mount dir] [--dev path] [--size-mb N] [--loops N] [--remount] [--log-dir dir]"
  exit 2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mount)   MOUNT_DIR="$2"; shift 2 ;;
    --dev)     DEV_PATH="$2"; shift 2 ;;
    --size-mb) SIZE_MB="$2"; shift 2 ;;
    --loops)   LOOPS="$2"; shift 2 ;;
    --remount) DO_REMOUNT=1; shift 1 ;;
    --log-dir) LOG_DIR="$2"; shift 2 ;;
    -h|--help) usage ;;
    *)         echo "Unknown option: $1"; usage ;;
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

cleanup() {
  rm -rf "$TEST_SUBDIR" 2>/dev/null || true
  sync || true
}
trap cleanup EXIT

log_msg "START USB stress: mount=$MOUNT_DIR dev=${DEV_PATH:-unknown} size_mb=$SIZE_MB loops=$LOOPS remount=$DO_REMOUNT"
df -h "$MOUNT_DIR" | tee -a "$SUMMARY_LOG"

FAIL_COUNT=0
for i in $(seq 1 "$LOOPS"); do
  SRC_FILE="$TEST_SUBDIR/src_${i}.bin"
  DST_FILE="$TEST_SUBDIR/dst_${i}.bin"

  T0=$(date +%s%3N)
  if ! dd if=/dev/urandom of="$SRC_FILE" bs=1M count="$SIZE_MB" conv=fsync status=none 2>>"$IO_LOG"; then
    log_msg "FAIL: Loop $i write failed"
    FAIL_COUNT=$((FAIL_COUNT + 1))
    continue
  fi
  sync
  T1=$(date +%s%3N)

  SRC_SHA="$(sha256sum "$SRC_FILE" | awk '{print $1}')"
  cp "$SRC_FILE" "$DST_FILE"
  sync
  T2=$(date +%s%3N)
  DST_SHA="$(sha256sum "$DST_FILE" | awk '{print $1}')"

  WRITE_MS=$((T1 - T0))
  READ_MS=$((T2 - T1))
  WRITE_MBPS=$(awk -v mb="$SIZE_MB" -v ms="$WRITE_MS" 'BEGIN { printf "%.2f", (ms>0 ? mb/(ms/1000.0) : 0) }')
  READ_MBPS=$(awk -v mb="$SIZE_MB" -v ms="$READ_MS" 'BEGIN { printf "%.2f", (ms>0 ? mb/(ms/1000.0) : 0) }')

  if [[ "$SRC_SHA" != "$DST_SHA" ]]; then
    log_msg "FAIL: Loop $i SHA-256 mismatch"
    FAIL_COUNT=$((FAIL_COUNT + 1))
  else
    log_msg "PASS: Loop $i write=${WRITE_MBPS} MB/s (${WRITE_MS}ms), read/verify=${READ_MBPS} MB/s (${READ_MS}ms)"
  fi

  rm -f "$SRC_FILE" "$DST_FILE"
  sync

  if [[ "$DO_REMOUNT" -eq 1 && -n "$DEV_PATH" ]]; then
    rmdir "$TEST_SUBDIR" 2>/dev/null || true
    if sudo -n umount "$MOUNT_DIR" && sudo -n mount "$DEV_PATH" "$MOUNT_DIR"; then
      mkdir -p "$TEST_SUBDIR"
      log_msg "PASS: Loop $i remount OK"
    else
      log_msg "FAIL: Loop $i remount failed"
      FAIL_COUNT=$((FAIL_COUNT + 1))
      break
    fi
  fi
done

(sudo -n dmesg -T 2>/dev/null || dmesg -T 2>/dev/null || true) > "$DMESG_AFTER"
diff -u "$DMESG_BEFORE" "$DMESG_AFTER" | grep -E '^\+[^+]' > "$DMESG_DELTA" || true
ERR_HITS=$(grep -ciE 'i/o error|Buffer I/O|timed out|reset high-speed|FAT-fs.*error|corrupt' "$DMESG_DELTA" || true)
log_msg "DMESG_DELTA_ERR_HITS=$ERR_HITS"

if [[ "$FAIL_COUNT" -eq 0 && "$ERR_HITS" -eq 0 ]]; then
  log_msg "OVERALL: PASS"
  exit 0
else
  log_msg "OVERALL: FAIL (fail_count=$FAIL_COUNT, dmesg_err_hits=$ERR_HITS)"
  exit 1
fi