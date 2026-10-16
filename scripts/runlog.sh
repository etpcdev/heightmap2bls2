#!/usr/bin/env bash
# scripts/runlog.sh LOGFILE CMD... — run CMD with output to LOGFILE and
# exit with CMD's real status. Pipes through tail/tee mask failures, so
# proof commands go through this instead of `| tail`.
set -u
LOG="$1"; shift
"$@" >"$LOG" 2>&1
code=$?
tail -5 "$LOG"
echo "exit=$code ($*)"
exit "$code"
