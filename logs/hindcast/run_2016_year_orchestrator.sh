#!/bin/bash
# One DEV1 orchestrator for remaining 2016 days through Q4 (20161231).
# Owns the full day chain: WPS, SWAN, ocnA0, ocnG, HDCST, post.
# Missing products are submitted here. Failures retry; this job does not exit.
# Keep 2015. No --day1. Writable: ft2 only. Exclude HDCAST racks.
set -u
export PATH="/usr/bin:/bin:${PATH:-}"
# bash + set -u: process-substitution tee wait must not abort the year.
trap 'set +u' EXIT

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
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/run_2016_forcing_lib.bash"

keep_preprocess_ahead() {
  if squeue -u "${USER}" -n y2016pre -h -o '%i' 2>/dev/null | grep -q .; then
    return 0
  fi
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] y2016pre not in queue; submit independent forcing filler"
  bash "${WORK_BASE}/logs/hindcast/run_2016_preprocess_ahead_submit.sh" \
    || echo "WARN y2016pre sbatch failed"
}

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

kick_post() {
  local day="$1" lock rc
  lock="${LOG_DIR}/KICK_POST_${day}"
  if job_named_live "postR2d_days" || job_named_live "post2d_days" \
    || job_named_live "postR3d_days" || job_named_live "post3d_days"; then
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] post arrays live; skip kick ${day}"
    return 0
  fi
  if ! lock_stale "${lock}" 20; then
    return 0
  fi
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] kick post ${day}"
  date -u +%Y-%m-%dT%H:%M:%SZ >"${lock}"
  set +e
  bash "${WORK_BASE}/postprocess/run_postprocess.bash" \
    --start "${day}" --end "${day}" --stage all --no-wait -v
  rc=$?
  set -u
  echo "POST_KICK_RC=${rc} ${day}"
  return 0
}

# Re-kick incomplete post for earlier rst-complete days (do not stall coupler).
kick_lagging_post() {
  local d="${HC_START}" n=0
  while [[ "${d}" -le "${HC_END}" && "${n}" -lt 4 ]]; do
    if rst_complete "${d}" && ! post_complete "${d}"; then
      kick_post "${d}"
      n=$((n + 1))
    fi
    d=$(date -d "${d} +1 day" +%Y%m%d)
  done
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
  local day="$1" prior q rc
  prior=$(date -d "${day} -1 day" +%Y%m%d)
  q="$(quarter_of "${day}")"
  if ! year_scratch_gate "$(year_days_inclusive "${day}" 20161231)"; then
    echo "WARN: scratch gate blocked ${day}; retry later"
    return 1
  fi
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${q} hindcast ${day} prior=${prior}"
  set +e
  RUN_LABEL="y2016_${q}_${day}" \
  PRIOR_DAY="${prior}" \
  RERUN_START="${day}" \
  RERUN_END="${day}" \
  IHT_SKIP_FINAL_WAIT=1 \
  IHT_RANGE_STAMP="${STAMP}_r${attempt:-0}_$(date -u +%H%M%S)" \
  IHT_RANGE_LOG="${LOG}" \
  IHT_HDCST_RETRIES="${IHT_HDCST_RETRIES:-5}" \
  bash "${SBATCH_ALIGN}"
  rc=$?
  set -u
  return "${rc}"
}

echo "skip complete Q1/earlier days; continue through Q4 20161231"
keep_preprocess_ahead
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
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] wait forcing ${day}+${pad}; y2016pre fills ahead"
    keep_preprocess_ahead
    ensure_lookahead_forcing "${day}"
    kick_lagging_post
    sleep 60
  done
  attempt=0
  while ! rst_complete "${day}"; do
    attempt=$((attempt + 1))
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] day ${day} try ${attempt}"
    if run_one_day "${day}"; then
      :
    else
      echo "WARN: hindcast ${day} failed; retry (year continues)"
    fi
    if rst_complete "${day}"; then
      break
    fi
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] hindcast ${day} incomplete; wait chain_ready (prep may still be running)"
    while ! chain_ready "${day}"; do
      keep_preprocess_ahead
      ensure_lookahead_forcing "${day}"
      sleep "${IHT_FORCE_WAIT_SLEEP:-300}"
    done
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] chain_ready again ${day}; cooldown before next HDCST"
    sleep "${IHT_HDCST_RETRY_SLEEP:-300}"
  done
  if ! post_complete "${day}"; then
    kick_post "${day}"
  fi
  kick_lagging_post
  day=$(date -d "${day} +1 day" +%Y%m%d)
done

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2016 year orchestrator reached ${HC_END}"
