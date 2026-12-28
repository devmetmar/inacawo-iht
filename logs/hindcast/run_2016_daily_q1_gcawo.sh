#!/bin/bash
# Q1 ocnG as soon as that day's ocnA0 exists. Independent of hindcast.
# Does not wait for the rest of Q1 a0. Writable: ft2 only.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_2016_GCAWO_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_2016_GCAWO_LOG:-${LOG_DIR}/y2016_daily_q1_gcawo_${STAMP}.log}"
START="${IHT_Q1_GCAWO_START:-20160401}"
END="${IHT_Q1_GCAWO_END:-20170101}"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y2016_daily_q1_gcawo_latest.log"
exec > >(tee -a "${LOG}") 2>&1

banner() {
  echo
  echo "================================================================"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"
  echo "================================================================"
}

die() {
  echo "ERROR: [$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*" >&2
  exit 1
}

# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

a0_ok() {
  local day="$1"
  local d="${ROMS_FORCING}/f${day}/ocnA0"
  [[ -f "${d}/ocean_clm.nc" && -f "${d}/ocean_bry.nc" ]]
}

g_ok() {
  local day="$1"
  local d="${ROMS_FORCING}/f${day}/ocnG"
  [[ -f "${d}/ocean_clm.nc" && -f "${d}/ocean_bry.nc" ]]
}

banner "Q1 daily ocnG start ${START}..${END}"
day="${START}"
while [[ "${day}" -le "${END}" ]]; do
  if g_ok "${day}"; then
    echo "skip ocnG ${day} (exists)"
    day=$(date -d "${day} +1 day" +%Y%m%d)
    continue
  fi
  banner "wait ocnA0 ${day} then gcawo"
  while ! a0_ok "${day}"; do
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] waiting ocnA0 ${day}"
    sleep 30
  done
  set +e
  stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
    --start "${day}" --end "${day}" --exact-dates \
    --stage roms-gcawo --partition DEV1 --wait -v
  rc=$?
  set -e
  if g_ok "${day}"; then
    echo "OCNG_OK ${day} (preprocess_rc=${rc})"
    day=$(date -d "${day} +1 day" +%Y%m%d)
    continue
  fi
  echo "WARN: gcawo ${day} rc=${rc}; retry in 60s (do not exit)"
  sleep 60
done
banner "Q1 daily ocnG finished ${END}"
