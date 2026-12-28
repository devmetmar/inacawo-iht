#!/bin/bash
# Independent 2016 forcing filler through pad 20170101.
# Does not wait on HDCST / y2016. Calendar-order real/SWAN/a0/gcawo.
# Keep 2015. Writable: ft2 only.
set -u
export PATH="/usr/bin:/bin:${PATH:-}"
trap 'set +u' EXIT

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_PRE_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_PRE_LOG:-${LOG_DIR}/y2016_pre_ahead_${STAMP}.log}"
PRE_START="${IHT_2016_PRE_START:-20160401}"
PRE_END="${IHT_2016_PRE_END:-20170101}"
export IHT_PRE_PARTITION="${IHT_PRE_PARTITION:-HDCAST}"
export IHT_FORCE_LEAD="${IHT_FORCE_LEAD:-10}"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y2016_pre_ahead_latest.log"
exec > >(tee -a "${LOG}") 2>&1

echo "================================================================"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2016 preprocess-ahead start job=${SLURM_JOB_ID:-none} ${PRE_START}..${PRE_END}"
echo "================================================================"

# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/run_2016_forcing_lib.bash"

forcing_span_done() {
  local d="${PRE_START}"
  while [[ "${d}" -le "${PRE_END}" ]]; do
    real_ok "${d}" || return 1
    swan_ok "${d}" || return 1
    a0_ok "${d}" || return 1
    g_ok "${d}" || return 1
    d=$(date -d "${d} +1 day" +%Y%m%d)
  done
  return 0
}

first_forcing_gap() {
  local d="${PRE_START}"
  while [[ "${d}" -le "${PRE_END}" ]]; do
    if ! real_ok "${d}" || ! swan_ok "${d}" || ! a0_ok "${d}" || ! g_ok "${d}"; then
      echo "${d}"
      return 0
    fi
    d=$(date -d "${d} +1 day" +%Y%m%d)
  done
  echo "${PRE_END}"
}

while ! forcing_span_done; do
  gap="$(first_forcing_gap)"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] first gap ${gap}; fill lookahead (no HDCST wait)"
  ensure_lookahead_forcing "${gap}"
  sleep 45
done

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2016 preprocess-ahead complete ${PRE_START}..${PRE_END}"
