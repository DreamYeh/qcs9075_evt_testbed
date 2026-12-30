#!/usr/bin/env bash
set -u

preflight_check() {
  local targets="$1"
  echo "[PREFLIGHT] targets=$targets"
}

capture_dmesg() {
  local phase="$1"
  local log_dir="$2"
  dmesg -T > "$log_dir/dmesg_${phase}.log" 2>&1 || true
}

check_dmesg_diff() {
  local log_dir="$1"
  local before="$log_dir/dmesg_before.log"
  local after="$log_dir/dmesg_after.log"
  if [[ ! -f "$before" || ! -f "$after" ]]; then
    echo 0
    return 0
  fi
  diff -u "$before" "$after" | grep -E '^\+.*(I/O error|Call Trace|PCIe AER|xhci.*error|nvme.*reset)' | wc -l
}