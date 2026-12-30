#!/usr/bin/env bash
set -u

DUR="${1:-60}"
MODE="${2:-all}"   # all | cpu | gpu | mem
LOG_DIR="${3:-/tmp/compute_${MODE}_$(date +%Y%m%d_%H%M%S)}"
mkdir -p "$LOG_DIR"

CSV="$LOG_DIR/telemetry.csv"
SUMMARY="$LOG_DIR/summary.txt"
echo "elapsed_s,ts,max_temp_mc,gpu_cur_freq,gpu_mode,mem_avail_kb,cpu_workers,gpu_backend" > "$CSV"

PIDS=()
GPU_BACKEND="NONE"
GPU_MODE="NA"
CLEANED=0

find_gpu_freq_path() {
  for p in \
    /sys/class/kgsl/kgsl-3d0/devfreq/cur_freq \
    /sys/class/devfreq/*kgsl*/cur_freq \
    /sys/class/devfreq/*gpu*/cur_freq \
    /sys/class/drm/card0/device/gt_cur_freq_mhz
  do
    if [ -r "$p" ]; then
      echo "$p"
      return 0
    fi
  done
  return 1
}

GPU_FREQ_PATH="$(find_gpu_freq_path || true)"

start_cpu() {
  local ncpu
  ncpu=$(nproc 2>/dev/null || echo 4)
  echo "$ncpu"
  local i=0
  while [ "$i" -lt "$ncpu" ]; do
    ( while :; do head -c 16M /dev/zero | sha256sum >/dev/null 2>&1; done ) &
    PIDS+=($!)
    i=$((i + 1))
  done
}

start_gpu() {
  export DISPLAY="${DISPLAY:-:1024}"
  for bin in glmark2-es2-wayland glmark2-es2-x11 glmark2 kmscube vkcube; do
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

cleanup() {
  [ "$CLEANED" -eq 1 ] && return 0
  CLEANED=1
  for p in "${PIDS[@]:-}"; do
    kill -TERM "$p" 2>/dev/null || true
  done
  wait 2>/dev/null || true
  rm -f /dev/shm/i280_mem_burn 2>/dev/null || true
  {
    echo "mode=$MODE"
    echo "duration_target_s=$DUR"
    echo "gpu_backend=$GPU_BACKEND"
    echo "gpu_freq_path=${GPU_FREQ_PATH:-NONE}"
    echo "dev_dri=$(ls /dev/dri 2>/dev/null | tr '\n' ' ')"
    echo "dev_kgsl=$(ls /dev/kgsl* 2>/dev/null | tr '\n' ' ')"
  } > "$SUMMARY"
}
trap cleanup INT TERM EXIT

CPU_W=0
case "$MODE" in
  all) CPU_W=$(start_cpu); start_gpu || true; start_mem ;;
  cpu) CPU_W=$(start_cpu) ;;
  gpu) start_gpu || true ;;
  mem) start_mem ;;
  *)   echo "Usage: $0 <seconds> [all|cpu|gpu|mem] [log_dir]"; exit 2 ;;
esac

START=$(date +%s)
echo "[COMPUTE][START] dur=${DUR}s mode=${MODE} cpu_workers=${CPU_W} gpu_backend=${GPU_BACKEND} -> $LOG_DIR"

while true; do
  NOW=$(date +%s)
  ELAPSED=$((NOW - START))
  [ "$ELAPSED" -ge "$DUR" ] && break

  MAX_T=0
  for f in /sys/class/thermal/thermal_zone*/temp; do
    [ -r "$f" ] || continue
    T=$(cat "$f" 2>/dev/null || echo 0)
    case "$T" in ''|*[!0-9]*) continue ;; esac
    [ "$T" -gt "$MAX_T" ] && MAX_T=$T
  done

  GFREQ="NA"
  if [ -n "${GPU_FREQ_PATH:-}" ] && [ -r "$GPU_FREQ_PATH" ]; then
    GFREQ=$(cat "$GPU_FREQ_PATH" 2>/dev/null || echo "NA")
  fi

  GPU_MODE="NA"
  for gp in /sys/class/kgsl/kgsl-3d0/devfreq/governor /sys/class/devfreq/*kgsl*/governor; do
    if [ -r "$gp" ]; then
      GPU_MODE=$(cat "$gp" 2>/dev/null || echo "NA")
      break
    fi
  done

  MEM_AVAIL=$(awk '/MemAvailable/ {print $2}' /proc/meminfo 2>/dev/null || echo "NA")
  echo "${ELAPSED},${NOW},${MAX_T},${GFREQ},${GPU_MODE},${MEM_AVAIL},${CPU_W},${GPU_BACKEND}" >> "$CSV"
  echo "[COMPUTE] ${ELAPSED}s/${DUR}s | temp_mc=${MAX_T} | gpu_freq=${GFREQ} (${GPU_MODE}) | mem_avail_kb=${MEM_AVAIL}"
  sleep 10
done

[ "$MODE" = "gpu" ] && [ "$GPU_BACKEND" = "MISSING_GPU_BIN" ] && exit 2
exit 0