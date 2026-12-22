#!/bin/bash
# 2016 staging: wait for downloads, then WPS / SWAN / ROMS. No CLS copy.
# Does not submit the hindcast orchestrator; that waits for 2016_FORCING_OK.
# Writable: ft2 only.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_2016_STAGE_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_2016_STAGE_LOG:-${LOG_DIR}/y2016_stage_${STAMP}.log}"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y2016_stage_latest.log"
exec > >(tee -a "${LOG}") 2>&1

banner() {
  echo
  echo "================================================================"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"
  echo "================================================================"
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

df_gate() {
  local avail_t min_t
  min_t="${MIN_SCRATCH_TIB:-40}"
  avail_t=$(df -B1 /scratch | awk 'NR==2 {printf "%d", $4/1024/1024/1024/1024}')
  echo "[df_gate] /scratch avail_TiB=${avail_t} min=${min_t}"
  [[ "${avail_t}" -ge "${min_t}" ]] || die "/scratch avail ${avail_t} TiB < ${min_t} TiB"
}

assert_ft2_path() {
  local p="$1"
  case "${p}" in
    /scratch/cawohdcst_ft2/*|/home/cawohdcst_ft2/*) ;;
    *) die "refusing non-ft2 path: ${p}" ;;
  esac
}

era5_complete() {
  local dir="$1"
  local f
  for f in era5_surface_part1.grib era5_surface_part2.grib era5_pl_part1.grib era5_pl_part2.grib; do
    [[ -f "${dir}/${f}" ]] || return 1
    [[ "$(stat -c%s "${dir}/${f}")" -gt 1000 ]] || return 1
  done
}

waves_complete() {
  local dir="$1"
  local f
  for f in era5_waves_part1.grib era5_waves_part2.grib; do
    [[ -f "${dir}/${f}" ]] || return 1
    [[ "$(stat -c%s "${dir}/${f}")" -gt 1000 ]] || return 1
  done
}

glorys_complete_range() {
  local day iso gfile
  day=20160101
  while [[ "${day}" -le 20170101 ]]; do
    iso=$(date -d "${day}" +%Y-%m-%d)
    gfile="${CAWO_INPUT}/mercator/GLORYS_Reanalysis_LO_${iso}T00:00:00.nc"
    [[ -f "${gfile}" ]] || return 1
    [[ "$(stat -c%s "${gfile}")" -gt 1000000 ]] || return 1
    day=$(date -d "${day} +1 day" +%Y%m%d)
  done
}

era5_range_complete() {
  local day
  day=20160101
  while [[ "${day}" -le 20170101 ]]; do
    era5_complete "${CAWO_INPUT}/era5/era5_${day}" || return 1
    waves_complete "${CAWO_INPUT}/era5_waves/era5_${day}" || return 1
    day=$(date -d "${day} +1 day" +%Y%m%d)
  done
}

download_running() {
  pgrep -f '/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/run_2016_era5_download.sh' >/dev/null \
    || pgrep -f '/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/run_2016_glorys_download.sh' >/dev/null
}

banner "2016 staging start"
echo "log=${LOG}"
echo "host=$(hostname) stamp=${STAMP}"

cd "${WORK_BASE}"
set --
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

FT2_IN="${CAWO_INPUT}"
assert_ft2_path "${FT2_IN}"
df_gate

MODEL_BIN="${MODEL_BASE}/binaries/no_ramp_tides/coawstM"
NEW_MD5="e9a23c3f6b13aaf26c5fdec8e8ade2b1"
bin_md5=$(md5sum "${MODEL_BIN}" | awk '{print $1}')
[[ "${bin_md5}" == "${NEW_MD5}" ]] || die "model binary md5 ${bin_md5} != ${NEW_MD5}"

PRIOR=20151231
FT2_RUN="${CAWO_HINDCAST_RUN}"
FT2_OUT="${CAWO_OUTPUT}"
wrf_n=$(ls "${FT2_RUN}/f${PRIOR}/wrfrst_d01_2016-01-01_12:00:00_"* 2>/dev/null | wc -l)
swan_n=$(ls "${FT2_RUN}/f${PRIOR}/swan_rst.20160101.120000.dat"* 2>/dev/null | wc -l)
roms_rst="${FT2_OUT}/f${PRIOR}/cawo_g2.8.0_rst_${PRIOR}_12.nc"
[[ "${wrf_n}" -eq 5952 ]] || die "wrfrst count ${wrf_n} != 5952 under f${PRIOR}"
[[ "${swan_n}" -eq 672 ]] || die "swan_rst count ${swan_n} != 672 under f${PRIOR}"
[[ -f "${roms_rst}" ]] || die "missing ROMS rst ${roms_rst}"
rst_sz=$(stat -c%s "${roms_rst}")
[[ "${rst_sz}" -ge 10000000000 ]] || die "ROMS rst too small ${rst_sz}"
echo "prior triad OK wrfrst=${wrf_n} swan=${swan_n} roms=${roms_rst} size=${rst_sz}"
echo "STAGE_TRIAD_OK"

banner "STAGE wait-downloads: ERA5 PL+waves and GLORYS for 20160101..20170101"
while true; do
  if era5_range_complete && glorys_complete_range; then
    echo "downloads complete on disk"
    break
  fi
  if ! download_running; then
    if era5_range_complete && glorys_complete_range; then
      break
    fi
    die "download processes exited before 2016 ERA5+GLORYS complete"
  fi
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] downloads still running"
  tail -n 1 "${LOG_DIR}/y2016_era5_latest.log" 2>/dev/null || true
  tail -n 1 "${LOG_DIR}/y2016_glorys_latest.log" 2>/dev/null || true
  sleep 60
done
echo "STAGE_DOWNLOADS_OK"
df_gate "after_downloads"

banner "STAGE wps: 20160102..20161231 on DEV1 (pads 20170101)"
stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
  --start 20160102 --end 20161231 \
  --stage wps \
  --partition DEV1 \
  --wait \
  -v

day=20160101
while [[ "${day}" -le 20170101 ]]; do
  real_dir="${WPS_RUN_DIR}/era5_${day}/real"
  assert_ft2_path "${WPS_RUN_DIR}/era5_${day}"
  for name in wrfinput_d01 wrfbdy_d01 wrflowinp_d01; do
    [[ -f "${real_dir}/${name}" ]] || die "missing ${real_dir}/${name}"
    [[ ! -L "${real_dir}/${name}" ]] || die "symlink ${real_dir}/${name}"
  done
  for sub in metgrid ungrib; do
    if [[ -d "${WPS_RUN_DIR}/era5_${day}/${sub}" ]]; then
      rm -rf "${WPS_RUN_DIR}/era5_${day}/${sub}"
      echo "pruned wps ${day}/${sub}"
    fi
  done
  echo "wps real OK ${day}"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "STAGE_WPS_OK"
df_gate "after_wps"

banner "STAGE swan: 20160102..20161231 (pads 20170101)"
stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
  --start 20160102 --end 20161231 \
  --stage swan \
  --partition DEV1 \
  --wait \
  -v

day=20160101
while [[ "${day}" -le 20170101 ]]; do
  swan_dir="${FT2_IN}/swan_bcs/era5_${day}"
  [[ -d "${swan_dir}" ]] || die "missing swan_bcs ${swan_dir}"
  swan_n=$(ls "${swan_dir}" | wc -l)
  [[ "${swan_n}" -eq 340 ]] || die "swan_bcs ${day} count ${swan_n} != 340"
  echo "swan OK ${day}"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "STAGE_SWAN_OK"

banner "STAGE roms: continuing forcing 20160102..20161231"
stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
  --start 20160102 --end 20161231 \
  --stage roms \
  --partition DEV1 \
  --wait \
  -v

day=20160101
while [[ "${day}" -le 20170101 ]]; do
  for f in ocean_clm.nc ocean_bry.nc; do
    path="${ROMS_FORCING}/f${day}/ocnG/${f}"
    [[ -f "${path}" ]] || die "missing ROMS forcing ${path}"
  done
  echo "roms forcing OK ${day}"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "STAGE_ROMS_OK"
echo "2016_FORCING_OK"
banner "2016 staging finished"
