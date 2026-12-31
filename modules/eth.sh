#!/usr/bin/env bash
set -u

IFACE="${ETH_IFACE:-enp5s0f0}"
MODE="${ETH_MODE:-quick}"          # quick | full | rem
PEER_IP="${ETH_PEER_IP:-192.168.1.2}"
DURATION="${1:-10}"
LOG_DIR="${2:-/tmp/eth_evt_${IFACE}_$(date +%Y%m%d_%H%M%S)}"
MIN_MBPS="${MIN_MBPS:-5000}"       # 10G default acceptance threshold (Mbps)
PARALLEL="${ETH_PARALLEL:-1}"
PORT="${ETH_PORT:-5201}"

mkdir -p "$LOG_DIR"
SUMMARY="$LOG_DIR/SUMMARY.txt"
: > "$SUMMARY"

RC=0
LINK_CHANGED=0
ORIG_AUTONEG=""
ORIG_SPEED=""
ORIG_DUPLEX=""

ts_now() { date '+%Y-%m-%d %H:%M:%S'; }
log_sum() {
  local line
  line="[$(ts_now)] $*"
  printf '%s\n' "$line" | tee -a "$SUMMARY"
}

restore_link() {
  local trap_rc=$?
  if [[ "$LINK_CHANGED" -eq 1 ]]; then
    if [[ "$ORIG_AUTONEG" == "on" ]]; then
      if ! sudo -n ethtool -s "$IFACE" autoneg on >"$LOG_DIR/restore.err" 2>&1; then
        log_sum "[ERROR] cleanup_eth (${MODE}): restore autoneg on failed: $(tr '\n' ' ' < "$LOG_DIR/restore.err")"
        RC=1
      else
        log_sum "[INFO] cleanup_eth (${MODE}): restored autoneg on"
      fi
    elif [[ -n "$ORIG_SPEED" ]]; then
      local args=(speed "$ORIG_SPEED" autoneg off)
      [[ -n "$ORIG_DUPLEX" ]] && args+=(duplex "$ORIG_DUPLEX")
      if ! sudo -n ethtool -s "$IFACE" "${args[@]}" >"$LOG_DIR/restore.err" 2>&1; then
        log_sum "[ERROR] cleanup_eth (${MODE}): restore speed ${ORIG_SPEED} failed: $(tr '\n' ' ' < "$LOG_DIR/restore.err")"
        RC=1
      else
        log_sum "[INFO] cleanup_eth (${MODE}): restored speed ${ORIG_SPEED}"
      fi
    fi
  fi
  ethtool "$IFACE" > "$LOG_DIR/ethtool_after.txt" 2>&1 || true
  if [[ "$RC" -ne 0 || "$trap_rc" -ne 0 ]]; then
    [[ "$RC" -eq 0 ]] && RC="$trap_rc"
    log_sum "FINAL: FAIL (rc=${RC})"
    exit "$RC"
  else
    log_sum "FINAL: PASS (rc=0)"
    exit 0
  fi
}
trap 'restore_link' EXIT INT TERM

# Environment fingerprint (EVT traceability)
{
  echo "ts=$(ts_now)"
  echo "iface=${IFACE} mode=${MODE} peer=${PEER_IP} duration=${DURATION} min_mbps=${MIN_MBPS} port=${PORT}"
  echo "kernel=$(uname -r)"
  if [[ -r /etc/os-release ]]; then
    grep -E '^(PRETTY_NAME|VERSION_ID)=' /etc/os-release || true
  fi
  ethtool -i "$IFACE" 2>&1 || true
} > "$LOG_DIR/env.txt"

# Required tools check (no silent skip)
for bin in iperf3 ethtool python3; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    log_sum "[ERROR] missing required tool: ${bin}"
    RC=1
    exit "$RC"
  fi
done

# Preflight check + Before evidence
CARRIER=$(cat "/sys/class/net/${IFACE}/carrier" 2>/dev/null || echo "0")
IP_ADDR=$(ip -4 -o addr show dev "$IFACE" 2>/dev/null | awk '{print $4}' | head -n1)
ETH_BEFORE=$(ethtool "$IFACE" 2>&1 || true)
printf '%s\n' "$ETH_BEFORE" > "$LOG_DIR/ethtool_before.txt"

LINK_DET=$(printf '%s\n' "$ETH_BEFORE" | awk -F': ' '/Link detected:/{print $2}' | head -n1)
ORIG_SPEED=$(printf '%s\n' "$ETH_BEFORE" | awk '/Speed:/{print $2}' | sed 's/Mb\/s//' | head -n1)
ORIG_DUPLEX=$(printf '%s\n' "$ETH_BEFORE" | awk '/Duplex:/{print $2}' | head -n1)
if printf '%s\n' "$ETH_BEFORE" | grep -qi 'Advertised link modes:.*Auto-negotiation'; then
  ORIG_AUTONEG="on"
else
  ORIG_AUTONEG="off"
fi

if [[ "$CARRIER" != "1" || "$LINK_DET" != "yes" || -z "$IP_ADDR" ]]; then
  log_sum "[FAIL] preflight failed: carrier=${CARRIER} link=${LINK_DET:-no} ip=${IP_ADDR:-none}"
  RC=1
  exit "$RC"
fi

run_iperf_json() {
  local tag="$1"
  shift
  local json_out="$LOG_DIR/iperf_${tag}.json"
  local err_out="$LOG_DIR/iperf_${tag}.err"

  if ! iperf3 -c "$PEER_IP" -p "$PORT" -P "$PARALLEL" -t "$DURATION" -J "$@" >"$json_out" 2>"$err_out"; then
    local reason
    reason=$(grep -E 'Connection refused|No route to host|Network is unreachable|timed out|unable to connect|error -' "$err_out" | head -n1 || true)
    log_sum "[FAIL] ${tag}: ${reason:-iperf3_command_failed}"
    RC=1
    return 1
  fi

  local parsed
  if ! parsed=$(python3 - "$json_out" "$MIN_MBPS" "$tag" 2>"$LOG_DIR/parse_${tag}.err" <<'PY'
import json, sys
path, min_mbps, tag = sys.argv[1], float(sys.argv[2]), sys.argv[3]
with open(path, 'r', encoding='utf-8', errors='replace') as f:
    d = json.load(f)
end = d.get("end", {})
tx_bps = float(end.get("sum_sent", {}).get("bits_per_second", 0.0) or 0.0)
rx_bps = float(end.get("sum_received", {}).get("bits_per_second", 0.0) or 0.0)
retr = end.get("sum_sent", {}).get("retransmits", -1)
tx_mbps = tx_bps / 1e6
rx_mbps = rx_bps / 1e6
if tag == "rx":
    measured = rx_mbps if rx_mbps > 0 else tx_mbps
elif tag == "tx":
    measured = tx_mbps if tx_mbps > 0 else rx_mbps
else:
    measured = min(tx_mbps, rx_mbps) if (tx_mbps > 0 and rx_mbps > 0) else max(tx_mbps, rx_mbps)
status = "PASS" if measured >= min_mbps else "FAIL"
print(f"{status}|{tx_mbps:.1f}|{rx_mbps:.1f}|{measured:.1f}|{retr}")
PY
  ); then
    log_sum "[FAIL] ${tag}: json_parse_error ($(tr '\n' ' ' < "$LOG_DIR/parse_${tag}.err"))"
    RC=1
    return 1
  fi

  IFS='|' read -r status tx_m rx_m meas_m retr <<< "$parsed"
  log_sum "[${status}] ${tag}: tx=${tx_m} rx=${rx_m} measured=${meas_m} vs min=${MIN_MBPS} Mbps retr=${retr}"
  if [[ "$status" != "PASS" ]]; then
    RC=1
    return 1
  fi
}

case "$MODE" in
  quick)
    run_iperf_json "tx" || true
    run_iperf_json "rx" -R || true
    ;;
  full|rem)
    run_iperf_json "bidir" --bidir || true
    ;;
  *)
    log_sum "[ERROR] unsupported mode: ${MODE}"
    RC=1
    ;;
esac

if [[ "$MODE" == "full" || "$MODE" == "rem" ]]; then
  for spd in 1000 100; do
    if ! sudo -n ethtool -s "$IFACE" speed "$spd" autoneg off >"$LOG_DIR/ethtool_${spd}.err" 2>&1; then
      log_sum "[ERROR] ethtool speed ${spd} failed: $(tr '\n' ' ' < "$LOG_DIR/ethtool_${spd}.err")"
      RC=1
      break
    fi
    LINK_CHANGED=1
    ok=0
    cur=""
    det=""
    for _ in $(seq 1 10); do
      info=$(ethtool "$IFACE" 2>/dev/null || true)
      cur=$(printf '%s\n' "$info" | awk '/Speed:/{print $2}' | head -n1)
      det=$(printf '%s\n' "$info" | awk -F': ' '/Link detected:/{print $2}' | head -n1)
      if [[ "$det" == "yes" && "$cur" == "${spd}Mb/s" ]]; then
        ok=1
        break
      fi
      sleep 1
    done
    if [[ "$ok" -ne 1 ]]; then
      log_sum "[FAIL] speed_${spd}: link timeout or speed mismatch (cur=${cur:-unknown} det=${det:-no})"
      RC=1
    elif ! ping -c 3 -W 1 "$PEER_IP" >"$LOG_DIR/ping_${spd}.log" 2>&1; then
      log_sum "[FAIL] speed_${spd}: ping failed"
      RC=1
    else
      log_sum "[PASS] speed_${spd}: link & ping ok (speed=${cur})"
    fi
  done
fi

exit "$RC"
