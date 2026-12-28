#!/bin/bash
# Q1 unattended recovery. Survives waiter death, afterok-on-completed,
# failed orchestrator (rest of chain cancelled), and post kick killed by
# Slurm epilog. Does not scancel the live afterok chain. Writable: ft2 only.
set -u
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_2016_WATCH_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_2016_WATCH_LOG:-${LOG_DIR}/y2016_q1_watchdog_${STAMP}.log}"
SBATCH="${LOG_DIR}/run_2015_range_cls_align.sbatch"
HC_START="${IHT_Q1_HC_START:-20160101}"
HC_END="${IHT_Q1_HC_END:-20161231}"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y2016_q1_watchdog_latest.log"
exec > >(tee -a "${LOG}") 2>&1

echo "================================================================"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] Q1 watchdog start ${HC_START}..${HC_END}"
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

live_named() {
  squeue -u "${USER}" -n "$1" -h -o '%F' 2>/dev/null | awk 'NR==1{print; exit}'
}

chain_ready() {
  local day="$1" pad r n
  pad=$(date -d "${day} +1 day" +%Y%m%d)
  r="${WPS_RUN_DIR}/era5_${day}/real"
  [[ -f "${r}/wrfinput_d01" && ! -L "${r}/wrfinput_d01" ]] || return 1
  r="${WPS_RUN_DIR}/era5_${pad}/real"
  [[ -f "${r}/wrfinput_d01" && ! -L "${r}/wrfinput_d01" ]] || return 1
  n=$(ls "${CAWO_INPUT}/swan_bcs/era5_${day}" 2>/dev/null | wc -l)
  [[ "${n}" -eq 340 ]] || return 1
  n=$(ls "${CAWO_INPUT}/swan_bcs/era5_${pad}" 2>/dev/null | wc -l)
  [[ "${n}" -eq 340 ]] || return 1
  [[ -f "${ROMS_FORCING}/f${day}/ocnG/ocean_clm.nc" ]] || return 1
  [[ -f "${ROMS_FORCING}/f${pad}/ocnG/ocean_clm.nc" ]] || return 1
}

kick_post() {
  local day="$1" rc
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] watchdog post ${day}"
  bash "${WORK_BASE}/postprocess/run_postprocess.bash" \
    --start "${day}" --end "${day}" --stage all --no-wait -v
  rc=$?
  echo "WATCH_POST_RC=${rc} ${day}"
  return "${rc}"
}

submit_year_orch() {
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] watchdog launching y2016 orchestrator"
  bash "${WORK_BASE}/logs/hindcast/run_2016_daily_q1.sh" || echo "WARN y2016 sbatch failed"
}

submit_preprocess_ahead() {
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] watchdog launching y2016pre (forcing independent of HDCST)"
  bash "${WORK_BASE}/logs/hindcast/run_2016_preprocess_ahead_submit.sh" || echo "WARN y2016pre sbatch failed"
}

q1_done() {
  local d="${HC_START}"
  while [[ "${d}" -le "${HC_END}" ]]; do
    rst_complete "${d}" || return 1
    post_complete "${d}" || return 1
    d=$(date -d "${d} +1 day" +%Y%m%d)
  done
  return 0
}

while ! q1_done; do
  if [[ -z "$(live_named "y2016pre")" ]]; then
    submit_preprocess_ahead
  fi
  day="${HC_START}"
  while [[ "${day}" -le "${HC_END}" ]]; do
    if rst_complete "${day}"; then
      if ! post_complete "${day}"; then
        if [[ -z "$(live_named "postR2d_days")" && -z "$(live_named "post2d_days")" ]]; then
          pdir="${CAWO_POST}/ocean2d/f${day}"
          n=$(ls "${pdir}"/*.nc 2>/dev/null | wc -l)
          if [[ "${n}" -lt 24 ]]; then
            kick_post "${day}" || echo "WARN post sbatch ${day} failed; will retry"
          fi
        fi
      fi
      day=$(date -d "${day} +1 day" +%Y%m%d)
      continue
    fi
    if [[ -n "$(live_named "y2016")" || -n "$(live_named "q1_2016")" ]]; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] year orchestrator live; not submitting per-day jobs"
      break
    fi
    if [[ -n "$(live_named "q1d_${day}")" || -n "$(live_named "HDCST-FT")" ]]; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] in-flight ${day} (orchestrator or HDCST)"
      break
    fi
    prior=$(date -d "${day} -1 day" +%Y%m%d)
    if ! rst_complete "${prior}"; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] blocked ${day}: prior ${prior} rst missing and no live job"
      break
    fi
    # Launch even if pad ocnG is missing — year orch now kicks gcawo/real itself.
    submit_year_orch
    break
    break
  done
  sleep 120
done

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] Q1 watchdog: all rst+post counts present ${HC_START}..${HC_END}"
