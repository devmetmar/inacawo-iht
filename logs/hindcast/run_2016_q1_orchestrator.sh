#!/bin/bash
# One DEV1 orchestrator for all remaining 2016 Q1 days. Does not sbatch
# one job per day. Coupler days stay serial inside this process.
# Writable: ft2 only. Keep 2015 output. No --day1.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_RANGE_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_RANGE_LOG:-${LOG_DIR}/q1_2016_${STAMP}.log}"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/q1_2016_latest.log"
exec > >(tee -a "${LOG}") 2>&1

echo "================================================================"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] Q1 single orchestrator start job=${SLURM_JOB_ID:-none}"
echo "================================================================"

# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

rst_complete() {
  local rst="${CAWO_OUTPUT}/f${1}/cawo_g2.8.0_rst_${1}_12.nc" sz
  [[ -f "${rst}" ]] || return 1
  sz=$(stat -c%s "${rst}")
  [[ "${sz}" -ge 10000000000 ]]
}

post_complete() {
  local day="$1" n
  n=$(ls "${CAWO_POST}/ocean2d/f${day}"/*.nc 2>/dev/null | wc -l)
  [[ "${n}" -eq 24 ]] || return 1
  n=$(ls "${CAWO_POST}/ocean3d/f${day}"/*.nc 2>/dev/null | wc -l)
  [[ "${n}" -eq 8 ]] || return 1
  n=$(ls "${CAWO_POST}/wrf2d/f${day}"/*.nc 2>/dev/null | wc -l)
  [[ "${n}" -eq 8 ]] || return 1
  n=$(ls "${CAWO_POST}/wrf3d/f${day}"/inacawo_hindcast_wrf3d_*.nc 2>/dev/null | wc -l)
  [[ "${n}" -eq 8 ]]
}

echo "wait rst 20160102 (HDCST 660196 may still be running)"
while ! rst_complete 20160102; do
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] waiting rst 20160102"
  sleep 60
done

if ! post_complete 20160102; then
  echo "kick post 20160102"
  bash "${WORK_BASE}/postprocess/run_postprocess.bash" \
    --start 20160102 --end 20160102 --stage all --no-wait -v
fi

# Remaining Q1 in this same job (forcing already complete).
export RUN_LABEL=q1_2016
export PRIOR_DAY=20160102
export RERUN_START=20160103
export RERUN_END=20160331
export IHT_SKIP_FINAL_WAIT=0
export IHT_RANGE_STAMP="${STAMP}"
export IHT_RANGE_LOG="${LOG}"
bash "${WORK_BASE}/logs/hindcast/run_2015_range_cls_align.sh"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] Q1 single orchestrator finished"
