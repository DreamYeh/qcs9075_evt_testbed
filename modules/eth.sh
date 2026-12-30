#!/usr/bin/env bash
set -u

IFACE="${I280_ETH_IFACE:-enp5s0f0}"
PEER_IP="${I280_ETH_PEER:-192.168.1.2}"
PORT="${I280_ETH_PORT:-5201}"
MODE="${I280_ETH_MODE:-quick}"
DUR="${1:-30}"
LOG_DIR="${2:-/tmp/eth_adhoc}"
mkdir -p "$LOG_DIR"

SUMMARY="$LOG_DIR/eth_summary.log"
: > "$SUMMARY"

ORIG_AUTONEG=""
if command -v ethtool >/dev/null 2>&1; then
  ORIG_AUTONEG=$(sudo -n ethtool "$IFACE" 2>/dev/null | awk -F': ' '/Auto-negotiation:/{print $2; exit}' || true)
fi

cleanup_eth() {
  if [[ "$MODE" == "rem" ]] && command -v ethtool >/dev/null 2>&1; then
    sudo -n ethtool -s "$IFACE" autoneg on >/dev/null 2>&1 || true
  fi
}
trap cleanup_eth EXIT

if [[ ! -d "/sys/class/net/$IFACE" ]]; then
  echo "[ETH][ERROR] interface not found: $IFACE" | tee -a "$SUMMARY"
  exit 2
fi

{
  echo "[ETH] iface=$IFACE peer=$PEER_IP port=$PORT mode=$MODE dur=${DUR}s autoneg_orig=${ORIG_AUTONEG:-na}"
  ip -s link show "$IFACE" 2>&1 || true
  command -v ethtool >/dev/null 2>&1 && ethtool "$IFACE" 2>&1 || true
} > "$LOG_DIR/eth_before.log"

rc=0
if ! ping -c 3 -W 2 -I "$IFACE" "$PEER_IP" > "$LOG_DIR/ping.log" 2>&1; then
  echo "[ETH][WARN] ping $PEER_IP via $IFACE failed" | tee -a "$SUMMARY"
  rc=1
fi

if command -v iperf3 >/dev/null 2>&1; then
  timeout "$((DUR + 15))" iperf3 -c "$PEER_IP" -p "$PORT" -t "$DUR" -i 5 > "$LOG_DIR/iperf3_tcp.log" 2>&1
  irc=$?
  echo "[ETH] iperf3_tcp_rc=$irc" | tee -a "$SUMMARY"
  [[ "$irc" -eq 124 ]] && rc=2
  [[ "$irc" -ne 0 && "$rc" -eq 0 ]] && rc=1
fi

if [[ "$MODE" == "rem" || "$MODE" == "full" ]]; then
  for spd in 1000 100; do
    sudo -n ethtool -s "$IFACE" speed "$spd" duplex full autoneg off > "$LOG_DIR/ethtool_${spd}.log" 2>&1 || true
    sleep 2
    echo "[ETH][SPEED] target=${spd} -> $(ethtool "$IFACE" 2>/dev/null | awk -F': ' '/Speed:|Link detected:/{printf "%s ", $2}')" | tee -a "$SUMMARY"
  done
  sudo -n ethtool -s "$IFACE" autoneg on >/dev/null 2>&1 || true
fi

{
  ip -s link show "$IFACE" 2>&1 || true
  command -v ethtool >/dev/null 2>&1 && ethtool -S "$IFACE" 2>&1 | awk 'tolower($0) ~ /crc|fifo|overflow|drop|err|watchdog|carrier/' || true
} > "$LOG_DIR/eth_after.log"

exit "$rc"