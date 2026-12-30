#!/usr/bin/env bash
set -u

DUR="${1:-20}"
LOG_DIR="${2:-/tmp/wifi_adhoc}"
mkdir -p "$LOG_DIR"

IFACE="${I280_WIFI_IFACE:-wlp3s0}"
PEER="${I280_WIFI_PEER:-192.168.1.157}"
PORT="${I280_WIFI_PORT:-5201}"
WIFI_SCRIPT="${I280_WIFI_SCRIPT:-$HOME/i280_wifi.sh}"
SUMMARY="$LOG_DIR/wifi_summary.log"

{
  echo "[WIFI] iface=$IFACE peer=$PEER port=$PORT dur=${DUR}s"
  ip -br addr show "$IFACE" 2>&1 || true
  command -v nmcli >/dev/null 2>&1 && nmcli -f IN-USE,SSID,CHAN,RATE,SIGNAL,SECURITY dev wifi list ifname "$IFACE" 2>&1 || true
} > "$SUMMARY"

if [[ -x "$WIFI_SCRIPT" ]]; then
  timeout "$((DUR + 60))" bash "$WIFI_SCRIPT" "$IFACE" "$PEER" "$PORT" > "$LOG_DIR/wifi_script.log" 2>&1
  rc=$?
  echo "[WIFI] script_rc=$rc" | tee -a "$SUMMARY"
  [[ "$rc" -eq 124 ]] && exit 2
  exit "$rc"
fi

if ! ping -c 3 -W 2 -I "$IFACE" "$PEER" > "$LOG_DIR/ping.log" 2>&1; then
  echo "[WIFI][FAIL] ping $PEER via $IFACE failed" | tee -a "$SUMMARY"
  exit 1
fi

if command -v iperf3 >/dev/null 2>&1; then
  timeout "$((DUR + 15))" iperf3 -c "$PEER" -p "$PORT" -t "$DUR" -i 5 > "$LOG_DIR/iperf3.log" 2>&1
  rc=$?
  [[ "$rc" -eq 124 ]] && exit 2
  exit "$rc"
fi

exit 0