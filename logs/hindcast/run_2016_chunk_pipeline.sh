#!/bin/bash
# 2016 operator entry: Q1 only. Daily hindcast+post as soon as each day's
# forcing (D and D+1 pad) exists. Q2–Q4 hindcast stays serial after Q1 and
# is not launched from this script.
# Keep 2015 output. No --day1. Writable: ft2 only.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
exec bash "${WORK_BASE}/logs/hindcast/run_2016_daily_q1.sh"
