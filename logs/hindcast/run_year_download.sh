#!/bin/bash
# Download ERA5 sfc/PL/waves + GLORYS for one campaign year plus pad day.
# Usage: run_year_download.sh YYYY
# Skips valid files. Does not touch 2016 days except skipping complete 20170101 pad.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"
unset LD_PRELOAD || true
export IHT_KEEP_SLURM_ON_EXIT=1
trap '' PIPE
trap '' HUP

YEAR="${1:?usage: run_year_download.sh YYYY}"
WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_YEAR_DL_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_YEAR_DL_LOG:-${LOG_DIR}/y${YEAR}_download_${STAMP}.log}"
HEARTBEAT="${LOG_DIR}/y${YEAR}_download.heartbeat"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y${YEAR}_download_latest.log"
exec > >(tee -a "${LOG}") 2>&1

die() { echo "ERROR: [$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*" >&2; exit 1; }

# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/year_input_lib.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/scratch_use_gate.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/campaign_guard.bash"
assert_year_in_campaign "${YEAR}" || die "bad year ${YEAR}"

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} download start"
echo "log=${LOG}"
cd "${WORK_BASE}"
set --

download_should_stop() {
  if ! scratch_use_gate; then
    return 0
  fi
  return 1
}

load_env() {
  set --
  # shellcheck disable=SC1091
  source "${WORK_BASE}/setup_env.bash"
}

_iht_retry_until_ok 15 load_env download_should_stop || die "setup_env failed or scratch stop"
scratch_use_gate || die "scratch Use% >= 95"

START="$(year_start "${YEAR}")"
END="$(year_hindcast_end "${YEAR}")"
PAD="$(year_pad_end "${YEAR}")"
assert_not_2016_day "${START}" || die "start in 2016"
assert_ft2_path "${CAWO_INPUT}" || die "CAWO_INPUT"

download_complete() {
  year_product_complete "${YEAR}" sfc \
    && year_product_complete "${YEAR}" pl \
    && year_product_complete "${YEAR}" waves \
    && year_product_complete "${YEAR}" glorys
}

if download_complete; then
  echo "counts sfc=$(count_year_product "${YEAR}" sfc) pl=$(count_year_product "${YEAR}" pl) waves=$(count_year_product "${YEAR}" waves) glorys=$(count_year_product "${YEAR}" glorys)"
  echo "ERA5_SFC_${YEAR}_DOWNLOAD_OK"
  echo "ERA5_PL_${YEAR}_DOWNLOAD_OK"
  echo "ERA5_WAVES_${YEAR}_DOWNLOAD_OK"
  echo "GLORYS_${YEAR}_DOWNLOAD_OK"
  echo "DOWNLOAD_${YEAR}_OK"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} download already complete"
  exit 0
fi

run_download_once() {
  local rc=0
  scratch_use_gate || return 1
  _iht_heartbeat "${HEARTBEAT}"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] download ${START}-${END} pad ${PAD}"
  unset LD_PRELOAD || true
  bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
    --start "${START}" --end "${END}" \
    --stage download \
    --jobs 4 \
    --wait \
    -v || rc=$?
  scratch_use_gate || return 1
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] download rc=${rc}"
  echo "counts sfc=$(count_year_product "${YEAR}" sfc) pl=$(count_year_product "${YEAR}" pl) waves=$(count_year_product "${YEAR}" waves) glorys=$(count_year_product "${YEAR}" glorys)"
  download_complete
}

_iht_retry_until_ok 60 run_download_once download_should_stop || die "${YEAR} download stopped"

echo "ERA5_SFC_${YEAR}_DOWNLOAD_OK"
echo "ERA5_PL_${YEAR}_DOWNLOAD_OK"
echo "ERA5_WAVES_${YEAR}_DOWNLOAD_OK"
echo "GLORYS_${YEAR}_DOWNLOAD_OK"
echo "DOWNLOAD_${YEAR}_OK"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} download finished"
