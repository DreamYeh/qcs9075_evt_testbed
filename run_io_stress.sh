#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/report.sh"

TARGETS="cpu,gpu,usb,eth,wifi,nvme"
DURATION=60
USB_MOUNT="/mnt/usb"
USB_DEV=""
USB_SIZE_MB=256
USB_LOOPS=2
USB_REMOUNT=0
HB_INTERVAL=10
HB_CONSOLE=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --targets) TARGETS="$2"; shift 2 ;;
    --duration) DURATION="$2"; shift 2 ;;
    --usb-mount) USB_MOUNT="$2"; shift 2 ;;
    --usb-dev) USB_DEV="$2"; shift 2 ;;
    --usb-size-mb) USB_SIZE_MB="$2"; shift 2 ;;
    --usb-loops) USB_LOOPS="$2"; shift 2 ;;
    --usb-remount) USB_REMOUNT=1; shift 1 ;;
    --hb-interval) HB_INTERVAL="$2"; shift 2 ;;
    --no-hb) HB_CONSOLE=0; shift 1 ;;
    *) echo "Unknown arg: $1"; exit 2 ;;
  esac
done

RUN_TS="$(date +%Y%m%d_%H%M%S)"
LOG_DIR="$SCRIPT_DIR/logs/run_${RUN_TS}"
mkdir -p "$LOG_DIR"
RUNNER_LOG="$LOG_DIR/runner.log"

HB_PID=""

stop_hb() {
  if [[ -n "${HB_PID:-}" ]]; then
    kill "$HB_PID" 2>/dev/null || true
    wait "$HB_PID" 2>/dev/null || true
    HB_PID=""
  fi
}
trap 'stop_hb' EXIT INT TERM

start_hb() {
  local pid="$1"
  local label="$2"
  local interval="$3"
  local console_out="$4"

  [[ "$interval" -le 0 ]] && return 0

  (
    local t0 now elapsed line
    t0=$(date +%s)
    while kill -0 "$pid" 2>/dev/null; do
      now=$(date +%s)
      elapsed=$((now - t0))
      line="[HB +${elapsed}s] ${label} running (pid=${pid})"
      printf '%s\n' "$line" >> "$RUNNER_LOG"
      if [[ "$console_out" -eq 1 ]]; then
        printf '%s\n' "$line"
      fi
      sleep "$interval"
    done
  ) &
  HB_PID=$!
}

run_with_hb() {
  local label="$1"
  shift
  local start_ts end_ts rc
  start_ts=$(date +%s)
  printf '[START] %s (%s)\n' "$label" "$(date '+%Y-%m-%d %H:%M:%S')" | tee -a "$RUNNER_LOG"

  "$@" &
  local mod_pid=$!
  start_hb "$mod_pid" "$label" "$HB_INTERVAL" "$HB_CONSOLE"
  wait "$mod_pid"
  rc=$?
  stop_hb

  end_ts=$(date +%s)
  printf '[END] %s rc=%d elapsed=%ds\n' "$label" "$rc" "$((end_ts - start_ts))" | tee -a "$RUNNER_LOG"
  return "$rc"
}

preflight_check "$TARGETS"
capture_dmesg "before" "$LOG_DIR"
if [[ -x "$SCRIPT_DIR/lib/hwm_monitor.sh" ]]; then
  bash "$SCRIPT_DIR/lib/hwm_monitor.sh" --json > "$LOG_DIR/hwm_before.json" 2>/dev/null || true
fi

declare -A RCS
IFS=',' read -r -a TARGET_ARR <<< "$TARGETS"

COMPUTE_MODES=()
RUN_USB=0; RUN_ETH=0; RUN_WIFI=0; RUN_NVME=0
for t in "${TARGET_ARR[@]}"; do
  case "$t" in
    all) COMPUTE_MODES=("all"); RUN_USB=1; RUN_ETH=1; RUN_WIFI=1; RUN_NVME=1 ;;
    cpu|gpu|mem) COMPUTE_MODES+=("$t") ;;
    usb) RUN_USB=1 ;;
    eth) RUN_ETH=1 ;;
    wifi) RUN_WIFI=1 ;;
    nvme) RUN_NVME=1 ;;
    *) echo "[WARN] skip unsupported target: $t" ;;
  esac
done

if [[ "${#COMPUTE_MODES[@]}" -gt 0 ]] && [[ -f "$SCRIPT_DIR/modules/compute.sh" ]]; then
  C_MODE="cpu"
  [[ " ${COMPUTE_MODES[*]} " == *" all "* || "${#COMPUTE_MODES[@]}" -gt 1 ]] && C_MODE="all"
  run_with_hb "compute:${C_MODE}" bash "$SCRIPT_DIR/modules/compute.sh" "$DURATION" "$C_MODE" "$LOG_DIR/compute"
  RCS["compute"]=$?
fi
if [[ "$RUN_ETH" -eq 1 ]]; then
  run_with_hb "eth" bash "$SCRIPT_DIR/modules/eth.sh" "$DURATION" "$LOG_DIR/eth"
  RCS["eth"]=$?
fi
if [[ "$RUN_WIFI" -eq 1 ]]; then
  run_with_hb "wifi" bash "$SCRIPT_DIR/modules/wifi.sh" "$DURATION" "$LOG_DIR/wifi"
  RCS["wifi"]=$?
fi
if [[ "$RUN_NVME" -eq 1 ]]; then
  run_with_hb "nvme" bash "$SCRIPT_DIR/modules/nvme.sh" "$DURATION" "$LOG_DIR/nvme"
  RCS["nvme"]=$?
fi
if [[ "$RUN_USB" -eq 1 ]] && [[ -f "$SCRIPT_DIR/modules/usb.sh" ]]; then
  USB_ARGS=(--mount "$USB_MOUNT" --size-mb "$USB_SIZE_MB" --loops "$USB_LOOPS" --log-dir "$LOG_DIR/usb")
  [[ -n "$USB_DEV" ]] && USB_ARGS+=(--dev "$USB_DEV")
  [[ "$USB_REMOUNT" -eq 1 ]] && USB_ARGS+=(--remount)
  run_with_hb "usb" bash "$SCRIPT_DIR/modules/usb.sh" "${USB_ARGS[@]}"
  RCS["usb"]=$?
fi

if [[ -x "$SCRIPT_DIR/lib/hwm_monitor.sh" ]]; then
  bash "$SCRIPT_DIR/lib/hwm_monitor.sh" --json > "$LOG_DIR/hwm_after.json" 2>/dev/null || true
fi
capture_dmesg "after" "$LOG_DIR"
KERN_ERR=$(check_dmesg_diff "$LOG_DIR")
FINAL_RC=$(write_summary "$LOG_DIR" "$TARGETS" "$DURATION" "$KERN_ERR" RCS)

echo "[DONE] log_dir=$LOG_DIR final_rc=$FINAL_RC" | tee -a "$RUNNER_LOG"
exit "$FINAL_RC"