#!/usr/bin/env bash
set -u

write_summary() {
  local log_dir="$1"
  local mode="$2"
  local duration="$3"
  local kernel_err="$4"
  local -n rc_ref="$5"

  local final_rc=0
  local txt="$log_dir/summary.txt"
  local json="$log_dir/summary.json"

  {
    echo "mode=$mode duration_sec=$duration kernel_err=$kernel_err"
    for k in "${!rc_ref[@]}"; do
      echo "$k: rc=${rc_ref[$k]}"
      [[ "${rc_ref[$k]}" -gt "$final_rc" ]] && final_rc="${rc_ref[$k]}"
    done
  } > "$txt"

  [[ "$kernel_err" -gt 0 && "$final_rc" -lt 2 ]] && final_rc=2

  {
    echo "{"
    echo "  \"mode\": \"$mode\","
    echo "  \"duration_sec\": $duration,"
    echo "  \"kernel_err\": $kernel_err,"
    echo "  \"final_rc\": $final_rc"
    echo "}"
  } > "$json"

  echo "$final_rc"
}