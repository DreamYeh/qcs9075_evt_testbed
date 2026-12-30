#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/report.sh"

TARGETS="cpu,gpu,usb"
DURATION=60
USB_MOUNT="/mnt/usb"
USB_DEV=""
USB_SIZE_MB=256
USB_LOOPS=2
USB_REMOUNT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --targets)      TARGETS="$2"; shift 2 ;;
    --duration)     DURATION="$2"; shift 2 ;;
    --usb-mount)    USB_MOUNT="$2"; shift 2 ;;
    --usb-dev)      USB_DEV="$2"; shift 2 ;;
    --usb-size-mb)  USB_SIZE_MB="$2"; shift 2 ;;
    --usb-loops)    USB_LOOPS="$2"; shift 2 ;;
    --usb-remount)  USB_REMOUNT=1; shift 1 ;;
    *)              echo "Unknown arg: $1"; exit 2 ;;
  esac
done

RUN_TS="$(date +%Y%m%d_%H%M%S)"
LOG_DIR="$SCRIPT_DIR/logs/run_${RUN_TS}"
mkdir -p "$LOG_DIR"

preflight_check "$TARGETS"
capture_dmesg "before" "$LOG_DIR"

declare -A RCS
IFS=',' read -r -a TARGET_ARR <<< "$TARGETS"

COMPUTE_MODES=()
RUN_USB=0
for t in "${TARGET_ARR[@]}"; do
  case "$t" in
    all) COMPUTE_MODES=("all"); RUN_USB=1 ;;
    cpu|gpu|mem) COMPUTE_MODES+=("$t") ;;
    usb) RUN_USB=1 ;;
    *) echo "[WARN] skip unsupported target: $t" ;;
  esac
done

if [[ "${#COMPUTE_MODES[@]}" -gt 0 ]]; then
  C_MODE="cpu"
  [[ " ${COMPUTE_MODES[*]} " == *" all "* ]] && C_MODE="all"
  [[ "${#COMPUTE_MODES[@]}" -gt 1 ]] && C_MODE="all"
  bash "$SCRIPT_DIR/modules/compute.sh" "$DURATION" "$C_MODE" "$LOG_DIR/compute"
  RCS["compute"]=$?
fi

if [[ "$RUN_USB" -eq 1 ]]; then
  USB_ARGS=(--mount "$USB_MOUNT" --size-mb "$USB_SIZE_MB" --loops "$USB_LOOPS" --log-dir "$LOG_DIR/usb")
  [[ -n "$USB_DEV" ]] && USB_ARGS+=(--dev "$USB_DEV")
  [[ "$USB_REMOUNT" -eq 1 ]] && USB_ARGS+=(--remount)
  bash "$SCRIPT_DIR/modules/usb.sh" "${USB_ARGS[@]}"
  RCS["usb"]=$?
fi

capture_dmesg "after" "$LOG_DIR"
KERN_ERR=$(check_dmesg_diff "$LOG_DIR")
FINAL_RC=$(write_summary "$LOG_DIR" "$TARGETS" "$DURATION" "$KERN_ERR" RCS)

echo "[DONE] log_dir=$LOG_DIR final_rc=$FINAL_RC"
exit "$FINAL_RC"