#!/bin/bash
# 2017-2026 input campaign: download year Y, then stage Y while downloading Y+1.
# Ignores 2016. No coupler submits. Resume-safe: skip complete download/stage gates.
# Transient failures retry until success or scratch Use% >= 95.
# 2026 pad day is 20270101.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"
unset LD_PRELOAD || true
export IHT_KEEP_SLURM_ON_EXIT=1
trap '' PIPE
trap '' HUP

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_CAMPAIGN_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_CAMPAIGN_LOG:-${LOG_DIR}/y2017_2025_campaign_${STAMP}.log}"
HEARTBEAT="${IHT_CAMPAIGN_HEARTBEAT:-${LOG_DIR}/y2017_2025_campaign.heartbeat}"
SUCCESS="${IHT_CAMPAIGN_SUCCESS_FILE:-${LOG_DIR}/y2017_2025_campaign.ok}"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y2017_2025_campaign_latest.log"
exec > >(tee -a "${LOG}") 2>&1

die() { echo "ERROR: [$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*" >&2; exit 1; }

# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/scratch_use_gate.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/year_input_lib.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/campaign_guard.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/preprocess/slurm_robust.bash"
_iht_campaign_lock "${LOG_DIR}/y2017_2025_campaign.lock" || die "campaign already running"

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2017-2026 input campaign start"
echo "log=${LOG}"
cd "${WORK_BASE}"
set --

campaign_should_stop() {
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

_iht_retry_until_ok 15 load_env campaign_should_stop || die "setup_env failed or scratch stop"
scratch_use_gate || die "scratch Use% >= 95"
_iht_wait_for_slurm

year_download_complete() {
  local y="$1"
  year_product_complete "${y}" sfc \
    && year_product_complete "${y}" pl \
    && year_product_complete "${y}" waves \
    && year_product_complete "${y}" glorys
}

year_forcing_complete() {
  local y="$1"
  year_product_complete "${y}" real \
    && year_product_complete "${y}" swan \
    && year_product_complete "${y}" roms
}

stage_pid=""
stage_year=""

wait_stage() {
  if [[ -n "${stage_pid}" ]]; then
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] wait stage ${stage_year} pid=${stage_pid}"
    local rc=0
    wait "${stage_pid}" || rc=$?
    if [[ "${rc}" -eq 0 ]] && year_forcing_complete "${stage_year}"; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] stage ${stage_year} rc=0"
      stage_pid=""
      stage_year=""
      return 0
    fi
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] stage ${stage_year} rc=${rc}; retry resume-safe"
    local year_now="${stage_year}"
    stage_pid=""
    stage_year=""
    _iht_retry_until_ok 60 bash "${LOG_DIR}/run_year_stage.sh" "${year_now}" campaign_should_stop \
      || die "stage ${year_now} stopped"
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] stage ${year_now} rc=0"
  fi
}

download_year() {
  local y="$1"
  if year_download_complete "${y}"; then
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] campaign download ${y} skip (already complete)"
    echo "DOWNLOAD_${y}_OK"
    return 0
  fi
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] campaign download ${y}"
  bash "${LOG_DIR}/run_year_download.sh" "${y}"
}

year=2017
while [[ "${year}" -le 2026 ]]; do
  _iht_heartbeat "${HEARTBEAT}"
  scratch_use_gate || die "scratch Use% >= 95"
  _iht_wait_for_slurm

  # Keep retrying this year's download. If a previous stage is running, do not
  # abandon it just because the next download failed.
  if ! download_year "${year}"; then
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] download ${year} failed; retry without dropping stage"
    _iht_retry_until_ok 60 download_year "${year}" campaign_should_stop \
      || die "download ${year} stopped"
  fi

  wait_stage

  if year_forcing_complete "${year}"; then
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] campaign stage ${year} skip (already complete)"
    echo "${year}_FORCING_OK"
  else
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] campaign stage ${year} launch"
    bash "${LOG_DIR}/run_year_stage.sh" "${year}" &
    stage_pid="$!"
    stage_year="${year}"
  fi
  year=$((year + 1))
done

wait_stage
date -u +%Y-%m-%dT%H:%M:%SZ > "${SUCCESS}"
echo "CAMPAIGN_2017_2026_INPUTS_OK"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2017-2026 input campaign finished"
