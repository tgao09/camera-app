#!/usr/bin/env bash
# Usage: scripts/run-xcodebuild.sh <log file> <xcodebuild arguments>
# Agents can only read the job's log, so the compiler's own error and warning lines are repeated at the end,
# each once and without the formatting that GitHub adds.
set -uo pipefail
log="$1"; shift
mkdir -p "$(dirname "$log")"
pretty() { if command -v xcbeautify >/dev/null; then xcbeautify --quiet; else grep -E 'error:|warning:|BUILD|TEST' || true; fi; }
xcodebuild "$@" 2>&1 | tee "$log" | pretty
status="${PIPESTATUS[0]}"
echo "=== Problems found (exit status $status)"
grep -E '(error|warning): |: Test .* (failed|recorded an issue)|Expectation failed|^\*\* ' "$log" | sed "s|$PWD/||g" | sort -u || true
echo "=== End of problems"
exit "$status"
