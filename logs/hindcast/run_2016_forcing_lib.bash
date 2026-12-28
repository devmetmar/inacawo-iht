#!/bin/bash
# Shared 2016 forcing checks + kicks. Sourced by year orch and y2016pre.
# Preprocess submits are independent of HDCST. Writable: ft2 only.

IHT_PRE_PARTITION="${IHT_PRE_PARTITION:-HDCAST}"
IHT_FORCE_LEAD="${IHT_FORCE_LEAD:-8}"
IHT_GCAWO_KICK_CAP="${IHT_GCAWO_KICK_CAP:-3}"

real_ok() {
  local r="${WPS_RUN_DIR}/era5_${1}/real"
  [[ -f "${r}/wrfinput_d01" && ! -L "${r}/wrfinput_d01" ]]
}

ungrib_ok() {
  compgen -G "${WPS_RUN_DIR}/era5_${1}/ungrib/FILE:*" >/dev/null
}

metgrid_ok() {
  compgen -G "${WPS_RUN_DIR}/era5_${1}/metgrid/met_em.d01*" >/dev/null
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

dir_busy() {
  local p="$1" mins="${2:-90}"
  [[ -d "${p}" ]] || return 1
  find "${p}" -type f -mmin -"${mins}" 2>/dev/null | grep -q .
}

lock_stale() {
  local lock="$1" mins="$2"
  [[ ! -f "${lock}" ]] && return 0
  [[ -n "$(find "${lock}" -mmin +"${mins}" 2>/dev/null)" ]]
}

job_named_live() {
  local name="$1"
  squeue -u "${USER}" -n "${name}" -h -t R,PD,CG 2>/dev/null | grep -q .
}

recent_gcawo_kicks() {
  find "${LOG_DIR}" -maxdepth 1 -name 'KICK_roms-gcawo_*' -mmin -120 2>/dev/null | wc -l
}

kick_stage() {
  local stage="$1" day="$2" lock_min="$3"
  local lock rc part
  part="${IHT_PRE_PARTITION}"
  lock="${LOG_DIR}/KICK_${stage}_${day}"
  if ! lock_stale "${lock}" "${lock_min}"; then
    return 0
  fi
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] kick ${stage} ${day} partition=${part}"
  date -u +%Y-%m-%dT%H:%M:%SZ >"${lock}"
  set +e
  bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
    --start "${day}" --end "${day}" --exact-dates \
    --stage "${stage}" --partition "${part}" --no-wait -v
  rc=$?
  set -u
  if [[ "${rc}" -ne 0 ]]; then
    echo "WARN: ${stage} ${day} preprocess_rc=${rc} (retry after lock ${lock_min}m)"
  fi
}

# Fill one calendar day. Does not wait on hindcast.
ensure_day_forcing() {
  local d="$1"

  if ! real_ok "${d}"; then
    if dir_busy "${WPS_RUN_DIR}/era5_${d}/real" 60 \
      || dir_busy "${WPS_RUN_DIR}/era5_${d}/metgrid" 60 \
      || dir_busy "${WPS_RUN_DIR}/era5_${d}/ungrib" 60; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] WPS ${d} already writing; skip kick"
    elif ! ungrib_ok "${d}"; then
      kick_stage ungrib "${d}" 40
    elif ! metgrid_ok "${d}"; then
      kick_stage metgrid "${d}" 40
    else
      kick_stage real "${d}" 40
    fi
  fi

  if ! swan_ok "${d}"; then
    if dir_busy "${CAWO_INPUT}/swan_bcs/era5_${d}" 40; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] swan ${d} already writing; skip kick"
    else
      kick_stage swan "${d}" 40
    fi
  fi

  if ! a0_ok "${d}"; then
    if dir_busy "${ROMS_FORCING}/f${d}/ocnA0" 90; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ocnA0 ${d} already writing; skip kick"
    elif job_named_live "forcing_parallel"; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] forcing_parallel live; skip ocnA0 ${d}"
    else
      kick_stage roms-a0 "${d}" 90
    fi
  fi

  if a0_ok "${d}" && ! g_ok "${d}"; then
    if dir_busy "${ROMS_FORCING}/f${d}/ocnG" 120; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] gcawo ${d} already writing; skip kick"
    elif [[ -f "${LOG_DIR}/KICK_GCAWO_${d}" ]] && ! lock_stale "${LOG_DIR}/KICK_GCAWO_${d}" 90; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] gcawo ${d} already kicked; skip"
    elif [[ "$(recent_gcawo_kicks)" -ge "${IHT_GCAWO_KICK_CAP}" ]]; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] gcawo kick cap ${IHT_GCAWO_KICK_CAP}; skip ${d}"
    else
      kick_stage roms-gcawo "${d}" 90
    fi
  fi
}

# Calendar-order lookahead from first day, independent of coupler progress.
ensure_lookahead_forcing() {
  local d="$1" end lead
  lead="${IHT_FORCE_LEAD}"
  end=$(date -d "${d} +${lead} day" +%Y%m%d)
  if [[ "${end}" -gt 20170101 ]]; then
    end=20170101
  fi
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] lookahead forcing ${d}..${end}"
  while [[ "${d}" -le "${end}" ]]; do
    ensure_day_forcing "${d}"
    d=$(date -d "${d} +1 day" +%Y%m%d)
  done
}
