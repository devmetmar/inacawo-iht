#!/bin/bash
# Stage WPS / SWAN / ROMS for one campaign year. Concurrent by model input.
# Exclusive HDCAST, no nodelist pin. No --day1. Does not submit coupler jobs.
# Usage: run_year_stage.sh YYYY
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

YEAR="${1:?usage: run_year_stage.sh YYYY}"
WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_YEAR_STAGE_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_YEAR_STAGE_LOG:-${LOG_DIR}/y${YEAR}_stage_${STAMP}.log}"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y${YEAR}_stage_latest.log"
exec > >(tee -a "${LOG}") 2>&1

die() { echo "ERROR: [$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*" >&2; exit 1; }

# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/year_input_lib.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/scratch_use_gate.bash"
assert_year_in_campaign "${YEAR}" || die "bad year ${YEAR}"

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} stage start"
echo "log=${LOG}"
cd "${WORK_BASE}"
set --
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"
scratch_use_gate || die "scratch Use% >= 95"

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
  scratch_use_gate || die "scratch Use% >= 95"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} ${stage} start ${START}-${END} pad ${PAD}"
  stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
    --start "${START}" --end "${END}" \
    --stage "${stage}" \
    --partition HDCAST \
    --wait \
    -v
}

# Launch each model-input stage as soon as its download gate is met.
pids=()
names=()

if year_product_complete "${YEAR}" sfc && year_product_complete "${YEAR}" pl; then
  if year_product_complete "${YEAR}" real; then
    echo "WPS ${YEAR} already complete; skip submit"
    prune_year_wps "${YEAR}"
  else
    run_stage wps &
    pids+=("$!")
    names+=("wps")
  fi
else
  echo "WPS ${YEAR} waiting: sfc=$(count_year_product "${YEAR}" sfc) pl=$(count_year_product "${YEAR}" pl)"
fi

if year_product_complete "${YEAR}" waves; then
  if year_product_complete "${YEAR}" swan; then
    echo "SWAN ${YEAR} already complete; skip submit"
  else
    run_stage swan &
    pids+=("$!")
    names+=("swan")
  fi
else
  echo "SWAN ${YEAR} waiting: waves=$(count_year_product "${YEAR}" waves)"
fi

if year_product_complete "${YEAR}" glorys; then
  if year_product_complete "${YEAR}" roms; then
    echo "ROMS ${YEAR} already complete; skip submit"
  else
    run_stage roms &
    pids+=("$!")
    names+=("roms")
  fi
else
  echo "ROMS ${YEAR} waiting: glorys=$(count_year_product "${YEAR}" glorys)"
fi

fail=0
i=0
while [[ "${i}" -lt "${#pids[@]}" ]]; do
  if wait "${pids[$i]}"; then
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} ${names[$i]} finished rc=0"
  else
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} ${names[$i]} finished rc=$?"
    fail=1
  fi
  i=$((i + 1))
done

prune_year_wps "${YEAR}"
scratch_use_gate || die "scratch Use% >= 95"

echo "counts real=$(count_year_product "${YEAR}" real) swan=$(count_year_product "${YEAR}" swan) roms=$(count_year_product "${YEAR}" roms)"
year_product_complete "${YEAR}" real || die "${YEAR} WPS real incomplete"
year_product_complete "${YEAR}" swan || die "${YEAR} SWAN incomplete"
year_product_complete "${YEAR}" roms || die "${YEAR} ROMS incomplete"
[[ "${fail}" -eq 0 ]] || die "${YEAR} one or more stages failed"
echo "${YEAR}_FORCING_OK"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${YEAR} stage finished"
