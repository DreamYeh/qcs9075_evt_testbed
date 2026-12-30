#!/usr/bin/env bash
set -u
source "$(dirname "$0")/lib/common.sh"
source "$(dirname "$0")/lib/report.sh"
echo "[RUN] targets=${1:-all} duration=${2:-10}"