#!/usr/bin/env bash
set -euo pipefail

DUR="${1:-60}"
MODE="${2:-all}"
LOG_DIR="${3:-.}"
mkdir -p "$LOG_DIR"

CSV="$LOG_DIR/telemetry.csv"
SUMMARY="$LOG_DIR/summary.txt"
echo "elapsed_s,ts,max_temp_mc,gpu_cur_freq,mem_avail_kb,cpu_workers,gpu_backend" > "$CSV"

PIDS=()
CLEANED=0
CPU_W=0
GPU_BACKEND="NONE"

find_gpu_freq_path() {
  for p in /sys/class/devfreq/*gpu*/cur_freq /sys/class/devfreq/3d00000.gpu/cur_freq /sys/devices/platform/*gpu*/devfreq/*/cur_freq; do
    if [ -r "$p" ]; then
      echo "$p"
      return 0
    fi
  done
  return 1
}
GPU_FREQ_PATH="$(find_gpu_freq_path || true)"

start_cpu() {
  local ncpu; ncpu=$(nproc 2>/dev/null || echo 4)
  CPU_W="$ncpu"
  local i=0
  while [ "$i" -lt "$ncpu" ]; do
    ( while :; do head -c 16M /dev/zero | sha256sum >/dev/null 2>&1; done ) &
    PIDS+=($!)
    i=$((i + 1))
  done
}

start_gpu() {
  export DISPLAY="${DISPLAY:-:1024}"
  for bin in glmark2-es2-wayland glmark2-es2-x11 glmark2 vkgears es2gears_x11 kmscube vkcube; do
    if command -v "$bin" >/dev/null 2>&1; then
      GPU_BACKEND="$bin"
      case "$bin" in
        glmark2*) "$bin" --run-forever >"$LOG_DIR/gpu_render.log" 2>&1 & ;;
        *)        "$bin" >"$LOG_DIR/gpu_render.log" 2>&1 & ;;
      esac
      PIDS+=($!)
      return 0
    fi
  done
  GPU_BACKEND="MISSING_GPU_BIN"
  return 1
}

start_mem() {
  (
    while :; do
      dd if=/dev/zero of=/dev/shm/i280_mem_burn bs=1M count=64 conv=fsync 2>/dev/null || true
      rm -f /dev/shm/i280_mem_burn
      sleep 2
    done
  ) &
  PIDS+=($!)
}

kill_pid_tree() {
  local pid="$1"
  local sig="$2"
  local child
  for child in $(pgrep -P "$pid" 2>/dev/null || true); do
    kill_pid_tree "$child" "$sig"
  done
  kill "-$sig" "$pid" 2>/dev/null || true
}

cleanup() {
  [ "$CLEANED" -eq 1 ] && return 0
  CLEANED=1

  local p
  for p in "${PIDS[@]:-}"; do
    kill_pid_tree "$p" TERM
  done
  sleep 0.3
  for p in "${PIDS[@]:-}"; do
    kill_pid_tree "$p" KILL
  done
  wait 2>/dev/null || true

  rm -f /dev/shm/i280_mem_burn 2>/dev/null || true
  {
    echo "mode=$MODE duration_target_s=$DUR gpu_backend=$GPU_BACKEND"
    echo "gpu_freq_path=${GPU_FREQ_PATH:-NONE}"
  } > "$SUMMARY"
}
trap cleanup INT TERM EXIT

case "$MODE" in
  all) start_cpu; start_gpu || true; start_mem ;;
  cpu) start_cpu ;;
  gpu) start_gpu || true ;;
  mem) start_mem ;;
  *) echo "Usage: $0 <seconds> [all|cpu|gpu|mem] [log_dir]"; exit 2 ;;
esac

START=$(date +%s)
while true; do
  NOW=$(date +%s)
  ELAPSED=$((NOW - START))
  REM=$((DUR - ELAPSED))
  [ "$REM" -le 0 ] && break

  MAX_T=0
  for f in /sys/class/thermal/thermal_zone*/temp; do
    [ -r "$f" ] || continue
    T=$(cat "$f" 2>/dev/null || echo 0)
    case "$T" in ''|*[!0-9]*) continue ;; esac
    [ "$T" -gt "$MAX_T" ] && MAX_T=$T
  done

  GFREQ="NA"
  [ -n "${GPU_FREQ_PATH:-}" ] && [ -r "$GPU_FREQ_PATH" ] && GFREQ=$(cat "$GPU_FREQ_PATH" 2>/dev/null || echo "NA")
  MEM_AVAIL=$(awk '/MemAvailable/ {print $2}' /proc/meminfo 2>/dev/null || echo "NA")
  echo "${ELAPSED},${NOW},${MAX_T},${GFREQ},${MEM_AVAIL},${CPU_W},${GPU_BACKEND}" >> "$CSV"

  SLEEP_S=$((REM < 10 ? REM : 10))
  sleep "$SLEEP_S"
done

[ "$MODE" = "gpu" ] && [ "$GPU_BACKEND" = "MISSING_GPU_BIN" ] && exit 2
exit 0