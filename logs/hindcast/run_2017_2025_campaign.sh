#!/bin/bash
# 2017-2025 input campaign: download year Y, then stage Y while downloading Y+1.
# Leaves 2016 jobs/products untouched. No coupler submits.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_CAMPAIGN_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_CAMPAIGN_LOG:-${LOG_DIR}/y2017_2025_campaign_${STAMP}.log}"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y2017_2025_campaign_latest.log"
exec > >(tee -a "${LOG}") 2>&1

die() { echo "ERROR: [$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*" >&2; exit 1; }

# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/scratch_use_gate.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/year_input_lib.bash"

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2017-2025 input campaign start"
echo "log=${LOG}"
scratch_use_gate || die "scratch Use% >= 95"

# Record live 2016 jobs; do not signal them.
echo "exclusion squeue at start:"
squeue -u "${USER}" -o '%.18i %.9P %.16j %.8T %R' || true

stage_pid=""
stage_year=""

wait_stage() {
  if [[ -n "${stage_pid}" ]]; then
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] wait stage ${stage_year} pid=${stage_pid}"
    if wait "${stage_pid}"; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] stage ${stage_year} rc=0"
    else
      die "stage ${stage_year} failed"
    fi
    stage_pid=""
    stage_year=""
  fi
}

year=2017
while [[ "${year}" -le 2025 ]]; do
  scratch_use_gate || die "scratch Use% >= 95"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] campaign download ${year}"
  bash "${LOG_DIR}/run_year_download.sh" "${year}"

  # One year of each model-input stage at a time: finish previous stage first.
  wait_stage

  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] campaign stage ${year} launch"
  bash "${LOG_DIR}/run_year_stage.sh" "${year}" &
  stage_pid="$!"
  stage_year="${year}"
  year=$((year + 1))
done

wait_stage
echo "CAMPAIGN_2017_2025_INPUTS_OK"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2017-2025 input campaign finished"
