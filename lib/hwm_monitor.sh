#!/usr/bin/env bash
set -euo pipefail

MODE="all"
FORMAT="table"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --all) MODE="all" ;;
    --volt) MODE="volt" ;;
    --temp) MODE="temp" ;;
    --json) FORMAT="json" ;;
    --help|-h) echo "Usage: hwm_monitor.sh [--all|--volt|--temp] [--json]"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
  shift
done

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  printf '%s' "$s"
}

collect_voltages() {
  local d f lbl_file lbl uv
  for d in /sys/bus/iio/devices/iio:device*; do
    [ -e "$d" ] || continue
    for f in "$d"/in_voltage*_input; do
      [ -e "$f" ] || continue
      lbl_file="${f%_input}_label"
      lbl=$([ -e "$lbl_file" ] && tr -d '\r\n' < "$lbl_file" || basename "$f")
      uv=$(tr -d '[:space:]' < "$f")
      [[ "$uv" =~ ^-?[0-9]+$ ]] || continue
      awk -v src="$(basename "$d")" -v lbl="$lbl" -v uv="$uv" -v path="$f" '
        BEGIN { printf "VOLT\t%s\t%s\t%.6f\t%s\t%s\n", src, lbl, uv / 1000000.0, uv, path }
      '
    done
  done
}

collect_temperatures() {
  local z t mc h name tf lf sub d f lbl_file lbl
  for z in /sys/class/thermal/thermal_zone*; do
    [ -e "$z" ] || continue
    [ -r "$z/temp" ] || continue
    t=$([ -r "$z/type" ] && tr -d '\r\n' < "$z/type" || basename "$z")
    mc=$(tr -d '[:space:]' < "$z/temp")
    [[ "$mc" =~ ^-?[0-9]+$ ]] || continue
    awk -v src="$(basename "$z")" -v lbl="$t" -v mc="$mc" -v path="$z/temp" '
      BEGIN { printf "TEMP\t%s\t%s\t%.3f\t%s\t%s\n", src, lbl, mc / 1000.0, mc, path }
    '
  done
  for h in /sys/class/hwmon/hwmon*; do
    [ -e "$h" ] || continue
    name=$([ -r "$h/name" ] && tr -d '\r\n' < "$h/name" || basename "$h")
    for tf in "$h"/temp*_input; do
      [ -e "$tf" ] || continue
      lf="${tf%_input}_label"
      sub=$([ -r "$lf" ] && tr -d '\r\n' < "$lf" || basename "$tf")
      mc=$(tr -d '[:space:]' < "$tf")
      [[ "$mc" =~ ^-?[0-9]+$ ]] || continue
      awk -v src="$(basename "$h")" -v lbl="$name ($sub)" -v mc="$mc" -v path="$tf" '
        BEGIN { printf "TEMP\t%s\t%s\t%.3f\t%s\t%s\n", src, lbl, mc / 1000.0, mc, path }
      '
    done
  done
  for d in /sys/bus/iio/devices/iio:device*; do
    [ -e "$d" ] || continue
    for f in "$d"/in_temp*_input; do
      [ -e "$f" ] || continue
      lbl_file="${f%_input}_label"
      lbl=$([ -r "$lbl_file" ] && tr -d '\r\n' < "$lbl_file" || basename "$f")
      mc=$(tr -d '[:space:]' < "$f")
      [[ "$mc" =~ ^-?[0-9]+$ ]] || continue
      awk -v src="$(basename "$d")" -v lbl="$lbl" -v mc="$mc" -v path="$f" '
        BEGIN { printf "TEMP\t%s\t%s\t%.3f\t%s\t%s\n", src, lbl, mc / 1000.0, mc, path }
      '
    done
  done
}

ROWS=""
if [[ "$MODE" == "all" || "$MODE" == "volt" ]]; then ROWS+=$(collect_voltages); ROWS+=$'\n'; fi
if [[ "$MODE" == "all" || "$MODE" == "temp" ]]; then ROWS+=$(collect_temperatures); ROWS+=$'\n'; fi

if [[ "$FORMAT" == "json" ]]; then
  ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  host=$(hostname)
  printf '{\n  "timestamp_utc": "%s",\n  "host": "%s",\n  "readings": [\n' "$(json_escape "$ts")" "$(json_escape "$host")"
  first=1
  while IFS=$'\t' read -r kind src lbl val raw path; do
    [ -n "${kind:-}" ] || continue
    [ "$first" -eq 0 ] && printf ',\n'
    first=0
    if [[ "$kind" == "VOLT" ]]; then unit="V"; raw_unit="uV"; else unit="C"; raw_unit="mC"; fi
    printf '    {"type":"%s","source":"%s","label":"%s","value":%s,"unit":"%s","raw":%s,"raw_unit":"%s","path":"%s"}' \
      "$(json_escape "$kind")" "$(json_escape "$src")" "$(json_escape "$lbl")" "$val" "$unit" "$raw" "$raw_unit" "$(json_escape "$path")"
  done <<< "$ROWS"
  printf '\n  ]\n}\n'
  exit 0
fi

printf "Timestamp : %s\nHost      : %s\n\n" "$(date '+%Y-%m-%d %H:%M:%S %Z')" "$(hostname)"
while IFS=$'\t' read -r kind src lbl val raw path; do
  [ -n "${kind:-}" ] || continue
  printf "%-6s %-14s %-30s %12s %s\n" "$kind" "$src" "$lbl" "$val" "$raw"
done <<< "$ROWS"