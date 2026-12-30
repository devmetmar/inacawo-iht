#!/bin/bash
# Stage WPS / SWAN / ROMS for one campaign year. Concurrent by model input.
# Exclusive HDCAST, no nodelist pin. No --day1. Does not submit coupler jobs.
# Usage: run_year_stage.sh YYYY
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"
unset LD_PRELOAD || true
export IHT_KEEP_SLURM_ON_EXIT=1
trap '' PIPE
trap '' HUP

YEAR="${1:?usage: run_year_stage.sh YYYY}"
WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_YEAR_STAGE_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_YEAR_STAGE_LOG:-${LOG_DIR}/y${YEAR}_stage_${STAMP}.log}"
HEARTBEAT="${LOG_DIR}/y${YEAR}_stage.heartbeat"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y${YEAR}_stage_latest.log"
exec > >(tee -a "${LOG}") 2>&1

die() { echo "ERROR: [$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*" >&2; exit 1; }

# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/year_input_lib.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/scratch_use_gate.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/campaign_guard.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/preprocess/slurm_robust.bash"
assert_year_in_campaign "${YEAR}" || die "bad year ${YEAR}"

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} stage start"
echo "log=${LOG}"
cd "${WORK_BASE}"
set --

stage_should_stop() {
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

_iht_retry_until_ok 15 load_env stage_should_stop || die "setup_env failed or scratch stop"
scratch_use_gate || die "scratch Use% >= 95"
_iht_wait_for_slurm

START="$(year_start "${YEAR}")"
END="$(year_hindcast_end "${YEAR}")"
PAD="$(year_pad_end "${YEAR}")"
assert_not_2016_day "${START}" || die "start in 2016"
assert_ft2_path "${CAWO_INPUT}" || die "CAWO_INPUT"
assert_ft2_path "${WPS_RUN_DIR}" || die "WPS_RUN_DIR"
assert_ft2_path "${ROMS_FORCING}" || die "ROMS_FORCING"

# Exclusive whole-node allocation on HDCAST; no nodelist pin.
export IHT_SBATCH_EXCLUSIVE=1
export IHT_SLURM_PARTITION=HDCAST

run_stage() {
  local stage="$1"
  local rc=0
  scratch_use_gate || return 1
  _iht_heartbeat "${HEARTBEAT}"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} ${stage} start ${START}-${END} pad ${PAD}"
  unset LD_PRELOAD || true
  bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
    --start "${START}" --end "${END}" \
    --stage "${stage}" \
    --partition HDCAST \
    --wait \
    -v || rc=$?
  if [[ "${rc}" -eq 0 ]]; then
    return 0
  fi
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} ${stage} rc=${rc}"
  return "${rc}"
}

if year_product_complete "${YEAR}" real \
  && year_product_complete "${YEAR}" swan \
  && year_product_complete "${YEAR}" roms; then
  prune_year_wps "${YEAR}"
  echo "counts real=$(count_year_product "${YEAR}" real) swan=$(count_year_product "${YEAR}" swan) roms=$(count_year_product "${YEAR}" roms)"
  echo "${YEAR}_FORCING_OK"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} stage already complete"
  exit 0
fi

# Launch each model-input stage as soon as its download gate is met.
# Incomplete downloads fail this stage so the campaign can retry download+stage.
pids=()
names=()
missing_gate=0

if year_product_complete "${YEAR}" sfc && year_product_complete "${YEAR}" pl; then
  if year_product_complete "${YEAR}" real; then
    echo "WPS ${YEAR} already complete; skip submit"
    prune_year_wps "${YEAR}"
  else
    _iht_retry_until_ok 30 run_stage wps stage_should_stop &
    pids+=("$!")
    names+=("wps")
  fi
else
  echo "WPS ${YEAR} waiting: sfc=$(count_year_product "${YEAR}" sfc) pl=$(count_year_product "${YEAR}" pl)"
  missing_gate=1
fi

if year_product_complete "${YEAR}" waves; then
  if year_product_complete "${YEAR}" swan; then
    echo "SWAN ${YEAR} already complete; skip submit"
  else
    _iht_retry_until_ok 30 run_stage swan stage_should_stop &
    pids+=("$!")
    names+=("swan")
  fi
else
  echo "SWAN ${YEAR} waiting: waves=$(count_year_product "${YEAR}" waves)"
  missing_gate=1
fi

if year_product_complete "${YEAR}" glorys; then
  if year_product_complete "${YEAR}" roms; then
    echo "ROMS ${YEAR} already complete; skip submit"
  else
    _iht_retry_until_ok 30 run_stage roms stage_should_stop &
    pids+=("$!")
    names+=("roms")
  fi
else
  echo "ROMS ${YEAR} waiting: glorys=$(count_year_product "${YEAR}" glorys)"
  missing_gate=1
fi

fail=0
i=0
while [[ "${i}" -lt "${#pids[@]}" ]]; do
  rc=0
  if wait "${pids[$i]}"; then
    rc=0
  else
    rc=$?
    fail=1
  fi
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} ${names[$i]} finished rc=${rc}"
  i=$((i + 1))
done

prune_year_wps "${YEAR}"
scratch_use_gate || die "scratch Use% >= 95"

echo "counts real=$(count_year_product "${YEAR}" real) swan=$(count_year_product "${YEAR}" swan) roms=$(count_year_product "${YEAR}" roms)"
year_product_complete "${YEAR}" real || die "${YEAR} WPS real incomplete"
year_product_complete "${YEAR}" swan || die "${YEAR} SWAN incomplete"
year_product_complete "${YEAR}" roms || die "${YEAR} ROMS incomplete"
[[ "${missing_gate}" -eq 0 ]] || die "${YEAR} download gate incomplete"
[[ "${fail}" -eq 0 ]] || die "${YEAR} one or more stages failed"
echo "${YEAR}_FORCING_OK"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} stage finished"
