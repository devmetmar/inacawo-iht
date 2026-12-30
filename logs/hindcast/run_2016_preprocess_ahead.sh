#!/bin/bash
# Independent 2016 preprocess orchestrator through pad 20170101.
# Fills WPS, SWAN, ocnA0 and ocnG for the whole year.
# Does not wait on HDCST / y2016. Keep 2015. Writable: ft2 only.
set -u
export PATH="/usr/bin:/bin:${PATH:-}"
trap 'set +u' EXIT

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_PRE_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_PRE_LOG:-${LOG_DIR}/y2016_pre_ahead_${STAMP}.log}"
PRE_START="${IHT_2016_PRE_START:-20160101}"
PRE_END="${IHT_2016_PRE_END:-20170101}"
export IHT_PRE_PARTITION="${IHT_PRE_PARTITION:-HDCAST}"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y2016_pre_ahead_latest.log"
exec > >(tee -a "${LOG}") 2>&1

echo "================================================================"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2016 preprocess-ahead start job=${SLURM_JOB_ID:-none} ${PRE_START}..${PRE_END}"
echo "================================================================"

# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/run_2016_pre_fill.bash"

while ! pre_span_done "${PRE_START}" "${PRE_END}"; do
  gap="$(pre_first_wps_gap "${PRE_START}" "${PRE_END}")"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] first WPS gap ${gap}; fill full year (no HDCST wait)"
  pre_fill_year "${PRE_START}" "${PRE_END}"
  sleep "${IHT_PRE_LOOP_SLEEP:-45}"
done

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2016 preprocess-ahead complete ${PRE_START}..${PRE_END}"
