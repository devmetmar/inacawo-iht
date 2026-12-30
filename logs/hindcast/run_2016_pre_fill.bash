#!/bin/bash
# Year-long 2016 preprocess fill. Independent of hindcast / y2016.
# Used only by run_2016_preprocess_ahead.sh. Writable: ft2 only.

IHT_PRE_PARTITION="${IHT_PRE_PARTITION:-HDCAST}"
IHT_PRE_UNGRIB_CAP="${IHT_PRE_UNGRIB_CAP:-8}"
IHT_PRE_METGRID_CAP="${IHT_PRE_METGRID_CAP:-4}"
IHT_PRE_REAL_CAP="${IHT_PRE_REAL_CAP:-2}"
IHT_PRE_SWAN_CAP="${IHT_PRE_SWAN_CAP:-4}"
IHT_PRE_A0_CAP="${IHT_PRE_A0_CAP:-4}"
IHT_PRE_GCAWO_CAP="${IHT_PRE_GCAWO_CAP:-8}"
IHT_PRE_DRY_RUN="${IHT_PRE_DRY_RUN:-0}"

pre_real_dir() {
  echo "${WPS_RUN_DIR}/era5_${1}/real"
}

pre_rsl_success() {
  local r="$1" f
  for f in "${r}/rsl.out.0000" "${r}/rsl.error.0000"; do
    if [[ -f "${f}" ]] && grep -q "SUCCESS COMPLETE REAL_EM INIT" "${f}"; then
      return 0
    fi
  done
  return 1
}

pre_rsl_present() {
  local r="$1"
  [[ -f "${r}/rsl.out.0000" || -f "${r}/rsl.error.0000" ]]
}

pre_real_files_present() {
  local r n
  r="$(pre_real_dir "$1")"
  for n in wrfinput_d01 wrfbdy_d01 wrflowinp_d01; do
    [[ -f "${r}/${n}" && ! -L "${r}/${n}" ]] || return 1
  done
}

# Real is complete only when products exist and real.exe finished cleanly.
# Truncated runs can leave wrfinput/wrfbdy/wrflowinp on disk after FATAL.
pre_real_ok() {
  local day="$1" r
  r="$(pre_real_dir "${day}")"
  pre_real_files_present "${day}" || return 1
  if pre_rsl_present "${r}"; then
    pre_rsl_success "${r}" || return 1
  fi
  return 0
}

pre_ungrib_ok() {
  compgen -G "${WPS_RUN_DIR}/era5_${1}/ungrib/FILE:*" >/dev/null
}

pre_metgrid_ok() {
  local day="$1" next hour stamp md
  md="${WPS_RUN_DIR}/era5_${day}/metgrid"
  next=$(date -d "${day} +1 day" +%Y-%m-%d)
  stamp=$(date -d "${day}" +%Y-%m-%d)
  for hour in 12 15 18 21; do
    [[ -f "${md}/met_em.d01.${stamp}_${hour}:00:00.nc" ]] || return 1
  done
  for hour in 00 03 06 09 12; do
    [[ -f "${md}/met_em.d01.${next}_${hour}:00:00.nc" ]] || return 1
  done
}

pre_swan_ok() {
  local n
  n=$(ls "${CAWO_INPUT}/swan_bcs/era5_${1}" 2>/dev/null | wc -l)
  [[ "${n}" -eq 340 ]]
}

pre_a0_ok() {
  [[ -f "${ROMS_FORCING}/f${1}/ocnA0/ocean_clm.nc" && -f "${ROMS_FORCING}/f${1}/ocnA0/ocean_bry.nc" ]]
}

pre_g_ok() {
  [[ -f "${ROMS_FORCING}/f${1}/ocnG/ocean_clm.nc" && -f "${ROMS_FORCING}/f${1}/ocnG/ocean_bry.nc" ]]
}

pre_dir_busy() {
  local p="$1" mins="${2:-90}"
  [[ -d "${p}" ]] || return 1
  find "${p}" -type f -mmin -"${mins}" 2>/dev/null | grep -q .
}

pre_lock_stale() {
  local lock="$1" mins="$2"
  [[ ! -f "${lock}" ]] && return 0
  [[ -n "$(find "${lock}" -mmin +"${mins}" 2>/dev/null)" ]]
}

pre_recent_kicks() {
  local stage="$1" mins="$2"
  find "${LOG_DIR}" -maxdepth 1 -name "KICK_PRE_${stage}_*" -mmin -"${mins}" 2>/dev/null | wc -l
}

pre_first_wps_gap() {
  local d="$1" end="$2"
  while [[ "${d}" -le "${end}" ]]; do
    if ! pre_real_ok "${d}"; then
      echo "${d}"
      return 0
    fi
    d=$(date -d "${d} +1 day" +%Y%m%d)
  done
  echo "${end}"
}

pre_fill_span_days() {
  local d="$1" end="$2" n=0
  while [[ "${d}" -le "${end}" ]]; do
    n=$((n + 1))
    d=$(date -d "${d} +1 day" +%Y%m%d)
  done
  echo "${n}"
}

pre_plan_wps_day() {
  local day="$1"
  if pre_real_ok "${day}"; then
    echo skip
    return 0
  fi
  if pre_dir_busy "${WPS_RUN_DIR}/era5_${day}/real" 60 \
    || pre_dir_busy "${WPS_RUN_DIR}/era5_${day}/metgrid" 60 \
    || pre_dir_busy "${WPS_RUN_DIR}/era5_${day}/ungrib" 60; then
    echo wait
    return 0
  fi
  if pre_real_files_present "${day}"; then
    echo quarantine
    return 0
  fi
  if ! pre_ungrib_ok "${day}"; then
    echo ungrib
    return 0
  fi
  if ! pre_metgrid_ok "${day}"; then
    # The metgrid job skips a day that has any met_em file, so a partial
    # window must be moved aside or it is never rebuilt.
    if compgen -G "${WPS_RUN_DIR}/era5_${day}/metgrid/met_em.d01*" >/dev/null; then
      echo quarantine-metgrid
      return 0
    fi
    echo metgrid
    return 0
  fi
  echo real
}

pre_quarantine() {
  local day="$1" sub="$2" r dest stamp
  r="${WPS_RUN_DIR}/era5_${day}/${sub}"
  [[ -d "${r}" ]] || return 0
  stamp=$(date -u +%Y%m%d_%H%M%S)
  dest="${WPS_RUN_DIR}/era5_${day}/${sub}.incomplete_${stamp}"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] quarantine incomplete ${sub} ${day}"
  if [[ "${IHT_PRE_DRY_RUN}" -eq 1 ]]; then
    echo "quarantine-${sub} ${day}" >>"${IHT_PRE_KICK_LOG:-/dev/stdout}"
    return 0
  fi
  mv "${r}" "${dest}"
}

pre_kick() {
  local stage="$1" day="$2" lock_min="$3" cap="$4"
  local lock shared rc
  if [[ "$(pre_recent_kicks "${stage}" 120)" -ge "${cap}" ]]; then
    # One line per stage per pass; a full-year pass would print hundreds.
    if [[ " ${PRE_CAP_NOTED:-} " != *" ${stage} "* ]]; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${stage} kick cap ${cap}; skip ${day} and later"
      PRE_CAP_NOTED="${PRE_CAP_NOTED:-} ${stage}"
    fi
    return 0
  fi
  lock="${LOG_DIR}/KICK_PRE_${stage}_${day}"
  # KICK_<stage>_<day> is the lock used by run_2016_forcing_lib.bash. Honour and
  # write it so the hindcast orchestrator never submits the same day twice.
  shared="${LOG_DIR}/KICK_${stage}_${day}"
  if ! pre_lock_stale "${lock}" "${lock_min}" || ! pre_lock_stale "${shared}" "${lock_min}"; then
    return 0
  fi
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] kick ${stage} ${day} partition=${IHT_PRE_PARTITION}"
  if [[ "${IHT_PRE_DRY_RUN}" -eq 1 ]]; then
    echo "${stage} ${day}" >>"${IHT_PRE_KICK_LOG:-/dev/stdout}"
    date -u +%Y-%m-%dT%H:%M:%SZ | tee "${lock}" >"${shared}"
    return 0
  fi
  date -u +%Y-%m-%dT%H:%M:%SZ | tee "${lock}" >"${shared}"
  set +e
  bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
    --start "${day}" --end "${day}" --exact-dates \
    --stage "${stage}" --partition "${IHT_PRE_PARTITION}" --no-wait -v
  rc=$?
  set -u
  if [[ "${rc}" -ne 0 ]]; then
    echo "WARN: ${stage} ${day} preprocess_rc=${rc} (retry after lock ${lock_min}m)"
  fi
}

pre_fill_wps_day() {
  local day="$1" action
  action="$(pre_plan_wps_day "${day}")"
  case "${action}" in
    skip|wait) return 0 ;;
    quarantine) pre_quarantine "${day}" real ;;
    quarantine-metgrid) pre_quarantine "${day}" metgrid ;;
    ungrib) pre_kick ungrib "${day}" 40 "${IHT_PRE_UNGRIB_CAP}" ;;
    metgrid) pre_kick metgrid "${day}" 40 "${IHT_PRE_METGRID_CAP}" ;;
    real) pre_kick real "${day}" 40 "${IHT_PRE_REAL_CAP}" ;;
  esac
}

pre_fill_force_day() {
  local day="$1"
  if ! pre_swan_ok "${day}"; then
    if pre_dir_busy "${CAWO_INPUT}/swan_bcs/era5_${day}" 40; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] swan ${day} already writing; skip kick"
    else
      pre_kick swan "${day}" 40 "${IHT_PRE_SWAN_CAP}"
    fi
  fi
  if ! pre_a0_ok "${day}"; then
    if pre_dir_busy "${ROMS_FORCING}/f${day}/ocnA0" 90; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ocnA0 ${day} already writing; skip kick"
    else
      pre_kick roms-a0 "${day}" 90 "${IHT_PRE_A0_CAP}"
    fi
  fi
  if pre_a0_ok "${day}" && ! pre_g_ok "${day}"; then
    if pre_dir_busy "${ROMS_FORCING}/f${day}/ocnG" 120; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] gcawo ${day} already writing; skip kick"
    else
      pre_kick roms-gcawo "${day}" 90 "${IHT_PRE_GCAWO_CAP}"
    fi
  fi
}

pre_span_done() {
  local d="$1" end="$2"
  while [[ "${d}" -le "${end}" ]]; do
    pre_real_ok "${d}" || return 1
    pre_swan_ok "${d}" || return 1
    pre_a0_ok "${d}" || return 1
    pre_g_ok "${d}" || return 1
    d=$(date -d "${d} +1 day" +%Y%m%d)
  done
  return 0
}

# One independent pass over the whole year. Does not wait on HDCST.
pre_fill_year() {
  local d="$1" end="$2"
  PRE_CAP_NOTED=""
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] year fill ${d}..${end} (no HDCST wait)"
  while [[ "${d}" -le "${end}" ]]; do
    pre_fill_wps_day "${d}"
    pre_fill_force_day "${d}"
    d=$(date -d "${d} +1 day" +%Y%m%d)
  done
}
