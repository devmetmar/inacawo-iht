#!/bin/bash
# One DEV1 orchestrator for remaining 2016 days through Q4 (20161231).
# Skips complete rst days. Waits for D+D+1 forcing. Serial warm-start.
# A failed coupler day is retried; the year job does not exit.
# Keep 2015. No --day1. Writable: ft2 only. Exclude HDCAST racks.
set -u
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_RANGE_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_RANGE_LOG:-${LOG_DIR}/y2016_orch_${STAMP}.log}"
SBATCH_ALIGN="${LOG_DIR}/run_2015_range_cls_align.sh"
HC_START="${IHT_2016_HC_START:-20160101}"
HC_END="${IHT_2016_HC_END:-20161231}"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y2016_orch_latest.log"
exec > >(tee -a "${LOG}") 2>&1

echo "================================================================"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2016 year orchestrator start job=${SLURM_JOB_ID:-none} ${HC_START}..${HC_END}"
echo "================================================================"

# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/year_scratch_gate.bash"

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

real_ok() {
  local r="${WPS_RUN_DIR}/era5_${1}/real"
  [[ -f "${r}/wrfinput_d01" && ! -L "${r}/wrfinput_d01" ]]
}

swan_ok() {
  local n
  n=$(ls "${CAWO_INPUT}/swan_bcs/era5_${1}" 2>/dev/null | wc -l)
  [[ "${n}" -eq 340 ]]
}

a0_ok() {
  [[ -f "${ROMS_FORCING}/f${1}/ocnA0/ocean_clm.nc" && -f "${ROMS_FORCING}/f${1}/ocnA0/ocean_bry.nc" ]]
}

g_ok() {
  [[ -f "${ROMS_FORCING}/f${1}/ocnG/ocean_clm.nc" && -f "${ROMS_FORCING}/f${1}/ocnG/ocean_bry.nc" ]]
}

chain_ready() {
  local day="$1" pad
  pad=$(date -d "${day} +1 day" +%Y%m%d)
  real_ok "${day}" && real_ok "${pad}" && swan_ok "${day}" && swan_ok "${pad}" && g_ok "${day}" && g_ok "${pad}"
}

ocng_busy() {
  local d="$1"
  [[ -d "${ROMS_FORCING}/f${d}/ocnG" ]] || return 1
  find "${ROMS_FORCING}/f${d}/ocnG" -type f -mmin -120 2>/dev/null | grep -q .
}

# If pad ocnG/real is missing, submit it here. Do not sit idle hoping another
# script is still alive (gcawo waiter has died twice).
kick_missing_piece() {
  local d="$1" lock
  if ! real_ok "${d}"; then
    lock="${LOG_DIR}/KICK_REAL_${d}"
    if [[ ! -f "${lock}" ]] || [[ "$(find "${lock}" -mmin +30 2>/dev/null)" ]]; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] kick real ${d}"
      date -u +%Y-%m-%dT%H:%M:%SZ >"${lock}"
      bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
        --start "${d}" --end "${d}" --exact-dates --stage real --partition DEV1 --no-wait -v \
        || echo "WARN real sbatch ${d}"
    fi
  fi
  if a0_ok "${d}" && ! g_ok "${d}"; then
    if squeue -u "${USER}" -n forcing_days -p DEV1 -h -t R,PD 2>/dev/null | grep -q .; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] DEV1 forcing_days already queued; skip kick ${d}"
      return 0
    fi
    if ocng_busy "${d}"; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] gcawo ${d} already writing; skip kick"
      return 0
    fi
    lock="${LOG_DIR}/KICK_GCAWO_${d}"
    if [[ ! -f "${lock}" ]] || [[ "$(find "${lock}" -mmin +120 2>/dev/null)" ]]; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] kick gcawo ${d}"
      date -u +%Y-%m-%dT%H:%M:%SZ >"${lock}"
      bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
        --start "${d}" --end "${d}" --exact-dates --stage roms-gcawo --partition DEV1 --no-wait -v \
        || echo "WARN gcawo sbatch ${d}"
    fi
  fi
}

kick_post() {
  local day="$1" rc
  bash "${WORK_BASE}/postprocess/run_postprocess.bash" \
    --start "${day}" --end "${day}" --stage all --no-wait -v
  rc=$?
  echo "POST_KICK_RC=${rc} ${day}"
  return "${rc}"
}

quarter_of() {
  local m
  m=$(date -d "$1" +%m)
  m=$((10#$m))
  if [[ "${m}" -le 3 ]]; then echo q1
  elif [[ "${m}" -le 6 ]]; then echo q2
  elif [[ "${m}" -le 9 ]]; then echo q3
  else echo q4
  fi
}

run_one_day() {
  local day="$1" prior q
  prior=$(date -d "${day} -1 day" +%Y%m%d)
  q="$(quarter_of "${day}")"
  year_scratch_gate "$(year_days_inclusive "${day}" 20161231)" || return 1
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${q} hindcast ${day} prior=${prior}"
  RUN_LABEL="y2016_${q}_${day}" \
  PRIOR_DAY="${prior}" \
  RERUN_START="${day}" \
  RERUN_END="${day}" \
  IHT_SKIP_FINAL_WAIT=1 \
  IHT_RANGE_STAMP="${STAMP}" \
  IHT_RANGE_LOG="${LOG}" \
  IHT_HDCST_RETRIES="${IHT_HDCST_RETRIES:-5}" \
  bash "${SBATCH_ALIGN}"
}

echo "skip complete Q1/earlier days; continue through Q4 20161231"
day="${HC_START}"
while [[ "${day}" -le "${HC_END}" ]]; do
  if rst_complete "${day}"; then
    if ! post_complete "${day}"; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] rst ok, post incomplete ${day}"
      kick_post "${day}" || echo "WARN post ${day}"
    fi
    day=$(date -d "${day} +1 day" +%Y%m%d)
    continue
  fi
  prior=$(date -d "${day} -1 day" +%Y%m%d)
  while ! rst_complete "${prior}"; do
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] wait prior rst ${prior}"
    sleep 60
  done
  while ! chain_ready "${day}"; do
    pad=$(date -d "${day} +1 day" +%Y%m%d)
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] wait forcing ${day}+${pad}; kick missing pieces"
    kick_missing_piece "${day}"
    kick_missing_piece "${pad}"
    sleep 60
  done
  attempt=0
  while ! rst_complete "${day}"; do
    attempt=$((attempt + 1))
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] day ${day} try ${attempt}"
    if run_one_day "${day}"; then
      :
    else
      echo "WARN: orchestrator day ${day} rc=$? — retry"
    fi
    if rst_complete "${day}"; then
      break
    fi
    sleep 60
  done
  if ! post_complete "${day}"; then
    kick_post "${day}" || echo "WARN post ${day}"
  fi
  day=$(date -d "${day} +1 day" +%Y%m%d)
done

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2016 year orchestrator reached ${HC_END}"
