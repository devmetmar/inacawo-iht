#!/bin/bash
# 2016 preprocess orchestrator: year-long fill, independent of hindcast.
# Breaks caught:
# - truncated real products counted as complete
# - WPS repair blocked behind a later ROMS ocnG gap
# - fill window limited to a short lookahead
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
LIB="${ROOT}/logs/hindcast/run_2016_pre_fill.bash"
ORCH="${ROOT}/logs/hindcast/run_2016_preprocess_ahead.sh"
HC="${ROOT}/logs/hindcast/run_2016_year_orchestrator.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

WORKDIR="$(mktemp -d)"
trap 'rm -rf "${WORKDIR}"' EXIT

export WPS_RUN_DIR="${WORKDIR}/wps_run"
export CAWO_INPUT="${WORKDIR}/cawo_input"
export ROMS_FORCING="${WORKDIR}/roms_forcing"
export LOG_DIR="${WORKDIR}/logs"
mkdir -p "${WPS_RUN_DIR}" "${CAWO_INPUT}/swan_bcs" "${ROMS_FORCING}" "${LOG_DIR}"

# Production change that fails this: treating wrfinput-only or FATAL real as done.
make_real() {
  local day="$1" kind="$2"
  local r="${WPS_RUN_DIR}/era5_${day}/real"
  mkdir -p "${r}"
  case "${kind}" in
    complete)
      printf 'input' >"${r}/wrfinput_d01"
      printf 'bdy' >"${r}/wrfbdy_d01"
      printf 'low' >"${r}/wrflowinp_d01"
      echo "d01 2016-12-05_12:00:00 real_em: SUCCESS COMPLETE REAL_EM INIT" >"${r}/rsl.out.0000"
      ;;
    truncated)
      printf 'input' >"${r}/wrfinput_d01"
      printf 'bdy' >"${r}/wrfbdy_d01"
      printf 'low' >"${r}/wrflowinp_d01"
      echo "FATAL CALLED FROM FILE:  <stdin>  LINE:     405" >"${r}/rsl.error.0000"
      echo "error opening met_em.d01.2016-12-06_12:00:00.nc" >>"${r}/rsl.error.0000"
      ;;
    missing)
      mkdir -p "${r}"
      ;;
    *)
      fail "unknown real fixture ${kind}"
      ;;
  esac
}

make_ungrib() {
  local day="$1"
  mkdir -p "${WPS_RUN_DIR}/era5_${day}/ungrib"
  echo "grib" >"${WPS_RUN_DIR}/era5_${day}/ungrib/FILE:2016-12-08_12"
}

make_metgrid_hours() {
  local day="$1"
  shift
  local md="${WPS_RUN_DIR}/era5_${day}/metgrid"
  mkdir -p "${md}"
  local hour
  for hour in "$@"; do
    echo "met" >"${md}/met_em.d01.${hour}.nc"
  done
}

make_swan() {
  local day="$1"
  local d="${CAWO_INPUT}/swan_bcs/era5_${day}"
  mkdir -p "${d}"
  local i
  for i in $(seq 1 340); do
    echo x >"${d}/bc_${i}"
  done
}

make_roms() {
  local day="$1" kind="$2"
  mkdir -p "${ROMS_FORCING}/f${day}/${kind}"
  echo clm >"${ROMS_FORCING}/f${day}/${kind}/ocean_clm.nc"
  echo bry >"${ROMS_FORCING}/f${day}/${kind}/ocean_bry.nc"
}

[[ -f "${LIB}" ]] || fail "missing ${LIB}"
# shellcheck disable=SC1090
source "${LIB}"

# --- completeness ---
make_real 20161204 complete
make_real 20161205 truncated
make_real 20161208 missing

pre_real_ok 20161204 || fail "complete real 20161204 should pass"
pass "complete real is accepted"

if pre_real_ok 20161205; then
  fail "truncated real 20161205 must not count as complete"
fi
pass "truncated real is rejected"

if pre_real_ok 20161208; then
  fail "missing real 20161208 must not count as complete"
fi
pass "missing real is rejected"

# --- WPS gap independent of ocnG ---
# June ocnG missing, December real truncated/missing. First WPS gap must be December.
d=20160608
while [[ "${d}" -le 20161204 ]]; do
  make_real "${d}" complete
  d=$(date -d "${d} +1 day" +%Y%m%d)
done
make_real 20161206 complete
make_real 20161207 truncated
make_roms 20160608 ocnA0
# no ocnG for 20160608

gap="$(pre_first_wps_gap 20160608 20161231)"
[[ "${gap}" == "20161205" ]] || fail "first WPS gap want 20161205, got ${gap}"
pass "WPS gap search ignores later ocnG holes and finds truncated December real"

# --- metgrid must cover the real window through next-day 12Z ---
make_ungrib 20161208
make_metgrid_hours 20161208 "2016-12-08_12:00:00" "2016-12-08_15:00:00"
if pre_metgrid_ok 20161208; then
  fail "partial metgrid 20161208 must not count as complete"
fi
pass "partial metgrid is rejected"

make_metgrid_hours 20161208 \
  "2016-12-08_12:00:00" "2016-12-08_15:00:00" "2016-12-08_18:00:00" \
  "2016-12-08_21:00:00" "2016-12-09_00:00:00" "2016-12-09_03:00:00" \
  "2016-12-09_06:00:00" "2016-12-09_09:00:00" "2016-12-09_12:00:00"
pre_metgrid_ok 20161208 || fail "full metgrid window 20161208 should pass"
pass "full metgrid window is accepted"

# --- planner repairs truncated real even when skip-valid would see files ---
# The fixture was just written. Age it so it looks like the 28 December failure.
touch -d '2026-12-28 14:02:54' "${WPS_RUN_DIR}/era5_20161205/real/wrfinput_d01" \
  "${WPS_RUN_DIR}/era5_20161205/real/wrfbdy_d01" \
  "${WPS_RUN_DIR}/era5_20161205/real/wrflowinp_d01" \
  "${WPS_RUN_DIR}/era5_20161205/real/rsl.error.0000"
action="$(pre_plan_wps_day 20161205)"
[[ "${action}" == "quarantine" ]] || fail "truncated real plan want quarantine, got ${action}"
pass "truncated real is planned for quarantine before rebuild"

# A real directory still being written must wait, not be moved aside.
touch "${WPS_RUN_DIR}/era5_20161205/real/wrfinput_d01"
action="$(pre_plan_wps_day 20161205)"
[[ "${action}" == "wait" ]] || fail "busy truncated real want wait, got ${action}"
pass "busy truncated real waits"

touch -d '2026-12-28 14:02:54' "${WPS_RUN_DIR}/era5_20161205/real/wrfinput_d01" \
  "${WPS_RUN_DIR}/era5_20161205/real/wrfbdy_d01" \
  "${WPS_RUN_DIR}/era5_20161205/real/wrflowinp_d01" \
  "${WPS_RUN_DIR}/era5_20161205/real/rsl.error.0000"
action="$(pre_plan_wps_day 20161205)"
[[ "${action}" == "quarantine" ]] || fail "stale truncated real want quarantine after busy check, got ${action}"
pass "stale truncated real is quarantined after the busy check"

# Fresh metgrid/ungrib output counts as busy; age it like a finished job.
age_day() {
  find "${WPS_RUN_DIR}/era5_${1}" -type f -exec touch -d '2026-12-28 14:02:54' {} +
}
age_day 20161208
action="$(pre_plan_wps_day 20161208)"
[[ "${action}" == "real" ]] || fail "complete metgrid + missing real want real, got ${action}"
pass "missing real with full metgrid plans real"

# --- partial metgrid is moved aside, then rebuilt ---
# Fails if a partial window is sent to the metgrid job, which skips it forever.
make_ungrib 20161209
make_metgrid_hours 20161209 "2016-12-09_12:00:00" "2016-12-09_15:00:00"
age_day 20161209
action="$(pre_plan_wps_day 20161209)"
[[ "${action}" == "quarantine-metgrid" ]] || fail "partial metgrid want quarantine-metgrid, got ${action}"
pre_fill_wps_day 20161209
compgen -G "${WPS_RUN_DIR}/era5_20161209/metgrid.incomplete_*/met_em.d01*" >/dev/null \
  || fail "partial metgrid files were not kept aside"
action="$(pre_plan_wps_day 20161209)"
[[ "${action}" == "metgrid" ]] || fail "after quarantine want metgrid, got ${action}"
pass "partial metgrid is moved aside and rebuilt"

# --- year fill is not a 10-day lookahead ---
# Production change that fails this: scanning only gap..gap+10.
fill_days="$(pre_fill_span_days 20160101 20170101)"
[[ "${fill_days}" == "367" ]] || fail "fill span want 367 days, got ${fill_days}"
pass "preprocess fill span covers 2016 plus pad day"

# Dry-run fill must still plan December WPS while June ocnG is missing.
export IHT_PRE_DRY_RUN=1
export IHT_PRE_KICK_LOG="${WORKDIR}/kicks.log"
: >"${IHT_PRE_KICK_LOG}"
make_swan 20161205
make_roms 20161205 ocnA0
make_roms 20161205 ocnG
pre_fill_year 20160608 20161231
grep -q '20161205' "${IHT_PRE_KICK_LOG}" || fail "year fill did not plan December WPS repair"
grep -q '20160608' "${IHT_PRE_KICK_LOG}" || fail "year fill did not plan missing June ocnG"
pass "year fill plans December WPS and June ocnG in the same pass"

# --- locks are shared with the hindcast orchestrator ---
[[ -f "${LOG_DIR}/KICK_roms-gcawo_20160608" ]] || fail "kick must write the shared lock"
: >"${IHT_PRE_KICK_LOG}"
date >"${LOG_DIR}/KICK_metgrid_20161230"
pre_kick metgrid 20161230 40 99
[[ ! -s "${IHT_PRE_KICK_LOG}" ]] || fail "fresh shared lock must block a second kick"
pass "kick locks are shared with the hindcast orchestrator"

# --- orchestrator wiring ---
grep -q 'run_2016_pre_fill.bash' "${ORCH}" || fail "preprocess orchestrator must source year-fill lib"
grep -q 'pre_fill_year' "${ORCH}" || fail "preprocess orchestrator must run year fill"
if grep -q 'ensure_lookahead_forcing' "${ORCH}"; then
  fail "preprocess orchestrator must not stay on short lookahead fill"
fi
pass "preprocess orchestrator uses year fill"

# Hindcast orchestrator stays unchanged by this task: still the year-run script.
grep -q 'run_2015_range_cls_align.sh' "${HC}" || fail "hindcast orchestrator missing expected runner"
pass "hindcast orchestrator file still present"

echo "ALL PASS"
