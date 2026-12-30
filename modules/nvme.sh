#!/usr/bin/env bash
set -u

DUR="${1:-60}"
LOG_DIR="${2:-/tmp/nvme_adhoc}"
mkdir -p "$LOG_DIR"

NVME_DEV="${I280_NVME_DEV:-/dev/nvme0n1}"
NVME_MOUNT="${I280_NVME_MOUNT:-}"
PCIE_ADDR="${I280_NVME_PCIE:-0001:01:00.0}"
SIZE_MIB="${I280_NVME_SIZE_MIB:-256}"
KEEP_ARTIFACTS="${I280_NVME_KEEP:-0}"
SUMMARY="$LOG_DIR/nvme_summary.log"

echo "[NVME] dev=$NVME_DEV mount=${NVME_MOUNT:-none} pcie=$PCIE_ADDR size_mib=${SIZE_MIB} dur=${DUR}s" > "$SUMMARY"

if command -v lspci >/dev/null 2>&1 && lspci -s "$PCIE_ADDR" >/dev/null 2>&1; then
  lspci -s "$PCIE_ADDR" -vv 2>/dev/null | awk '/LnkCap:|LnkSta:|DevSta:/{print}' > "$LOG_DIR/pcie_link.txt" || true
fi

if command -v nvme >/dev/null 2>&1 && [[ -e "$NVME_DEV" ]]; then
  nvme smart-log "$NVME_DEV" > "$LOG_DIR/smart_before.txt" 2>&1 || true
fi

if [[ -z "$NVME_MOUNT" ]] || ! mountpoint -q "$NVME_MOUNT"; then
  echo "[NVME][WARN] mount not set or not mounted; SMART snapshot only" | tee -a "$SUMMARY"
  exit 0
fi

WORK_DIR="$NVME_MOUNT/.i280_nvme_${RANDOM}_$$"
mkdir -p "$WORK_DIR"
cleanup_nvme() {
  if [[ "$KEEP_ARTIFACTS" -eq 0 ]]; then
    rm -rf "$WORK_DIR" 2>/dev/null || true
  fi
  sync || true
}
trap cleanup_nvme EXIT

SRC="$WORK_DIR/src.bin"
CHK="$WORK_DIR/chk.bin"
dd if=/dev/urandom of="$SRC" bs=1M count="$SIZE_MIB" conv=fsync status=none 2> "$LOG_DIR/dd_write.log"
w_rc=$?
SHA_SRC=$(sha256sum "$SRC" 2>/dev/null | awk '{print $1}')

sync
[[ -w /proc/sys/vm/drop_caches ]] && echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true

dd if="$SRC" of="$CHK" bs=1M iflag=direct status=none 2> "$LOG_DIR/dd_read.log"
r_rc=$?
SHA_CHK=$(sha256sum "$CHK" 2>/dev/null | awk '{print $1}')

if command -v nvme >/dev/null 2>&1 && [[ -e "$NVME_DEV" ]]; then
  nvme smart-log "$NVME_DEV" > "$LOG_DIR/smart_after.txt" 2>&1 || true
fi

if [[ "$w_rc" -ne 0 || "$r_rc" -ne 0 ]]; then
  echo "[NVME][FAIL] dd w_rc=$w_rc r_rc=$r_rc" | tee -a "$SUMMARY"
  exit 1
fi
if [[ "$SHA_SRC" != "$SHA_CHK" ]]; then
  echo "[NVME][FAIL] sha256 mismatch" | tee -a "$SUMMARY"
  exit 1
fi

echo "[NVME][PASS] sha256=${SHA_SRC:0:12}" | tee -a "$SUMMARY"
exit 0