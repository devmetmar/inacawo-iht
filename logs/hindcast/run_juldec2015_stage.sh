#!/bin/bash
# July-December 2015 staging and preprocess driver.
# Copy CLS ERA5/SWAN, download missing GLORYS, build WPS/SWAN/ROMS.
# Does not submit the hindcast orchestrator; that waits for the forcing gate.
# Writable: ft2 only. CLS /scratch/cawohdcst is read-only.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_JULDEC2015_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_JULDEC2015_LOG:-${LOG_DIR}/juldec2015_stage_${STAMP}.log}"
GLORYS_LOG="${LOG_DIR}/juldec2015_glorys_${STAMP}.log"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/juldec2015_stage_latest.log"
ln -sfn "${GLORYS_LOG}" "${LOG_DIR}/juldec2015_glorys_latest.log"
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

copy_tree() {
  local src="$1" dest="$2"
  mkdir -p "${dest}"
  cp -aL "${src}/." "${dest}/"
}

same_size() {
  local a="$1" b="$2"
  [[ -f "${a}" && -f "${b}" ]] || return 1
  [[ "$(stat -c%s "${a}")" -eq "$(stat -c%s "${b}")" ]]
}

banner "July-December 2015 staging start"
echo "log=${LOG}"
echo "glorys_log=${GLORYS_LOG}"
echo "host=$(hostname) stamp=${STAMP}"

cd "${WORK_BASE}"
set --
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

CLS=/scratch/cawohdcst/data
FT2_IN="${CAWO_INPUT}"
assert_ft2_path "${FT2_IN}"
df_gate

MODEL_BIN="${MODEL_BASE}/binaries/no_ramp_tides/coawstM"
NEW_MD5="e9a23c3f6b13aaf26c5fdec8e8ade2b1"
bin_md5=$(md5sum "${MODEL_BIN}" | awk '{print $1}')
[[ "${bin_md5}" == "${NEW_MD5}" ]] || die "model binary md5 ${bin_md5} != ${NEW_MD5}"

PRIOR=20150630
FT2_RUN="${CAWO_HINDCAST_RUN}"
FT2_OUT="${CAWO_OUTPUT}"
wrf_n=$(ls "${FT2_RUN}/f${PRIOR}/wrfrst_d01_2015-07-01_12:00:00_"* 2>/dev/null | wc -l)
swan_n=$(ls "${FT2_RUN}/f${PRIOR}/swan_rst.20150701.120000.dat"* 2>/dev/null | wc -l)
roms_rst="${FT2_OUT}/f${PRIOR}/cawo_g2.8.0_rst_${PRIOR}_12.nc"
[[ "${wrf_n}" -eq 5952 ]] || die "wrfrst count ${wrf_n} != 5952 under f${PRIOR}"
[[ "${swan_n}" -eq 672 ]] || die "swan_rst count ${swan_n} != 672 under f${PRIOR}"
[[ -f "${roms_rst}" ]] || die "missing ROMS rst ${roms_rst}"
rst_sz=$(stat -c%s "${roms_rst}")
[[ "${rst_sz}" -ge 10000000000 ]] || die "ROMS rst too small ${rst_sz}"
echo "prior triad OK wrfrst=${wrf_n} swan=${swan_n} roms=${roms_rst} size=${rst_sz}"
echo "STAGE_TRIAD_OK"

if pgrep -af "run_preprocess.bash --start 20160101 --end 20251231 --stage download" >/dev/null; then
  echo "NOTE: 2016-2025 download is still running; leaving it untouched"
else
  echo "NOTE: 2016-2025 download process not found"
fi

# Start GLORYS immediately. It does not need the ERA5 copy, and WPS can overlap.
banner "STAGE glorys: download 20150702..20151231 plus padding 20160101"
(
  set +e
  stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
    --start 20150702 --end 20151231 \
    --stage glorys \
    --partition DEV1 \
    --wait \
    -v
  echo "GLORYS_RC=$?"
) >"${GLORYS_LOG}" 2>&1 &
GLORYS_PID=$!
echo "GLORYS_PID=${GLORYS_PID} log=${GLORYS_LOG}"

banner "STAGE forcing copy: CLS → ft2"
FORCE_START=20150702
FORCE_END=20151231
day="${FORCE_START}"
copied=0
skipped=0
while [[ "${day}" -le "${FORCE_END}" ]]; do
  src_era5="${CLS}/era5/era5_${day}"
  dst_era5="${FT2_IN}/era5/era5_${day}"
  [[ -d "${src_era5}" ]] || die "CLS era5 missing ${day}"
  era5_complete "${src_era5}" || die "CLS era5 incomplete ${day}"
  if era5_complete "${dst_era5}" \
    && same_size "${src_era5}/era5_surface_part1.grib" "${dst_era5}/era5_surface_part1.grib" \
    && same_size "${src_era5}/era5_pl_part1.grib" "${dst_era5}/era5_pl_part1.grib"; then
    echo "era5 skip ${day}"
    skipped=$((skipped + 1))
  else
    echo "era5 copy ${day}"
    copy_tree "${src_era5}" "${dst_era5}"
    era5_complete "${dst_era5}" || die "FT2 era5 incomplete after copy ${day}"
    copied=$((copied + 1))
  fi

  if [[ "${day}" -le 20151230 ]]; then
    src_swan="${CLS}/swan_bcs/era5_${day}"
    dst_swan="${FT2_IN}/swan_bcs/era5_${day}"
    [[ -d "${src_swan}" ]] || die "CLS swan_bcs missing ${day}"
    swan_n=$(ls "${src_swan}" | wc -l)
    [[ "${swan_n}" -eq 340 ]] || die "CLS swan_bcs ${day} count ${swan_n} != 340"
    if [[ -d "${dst_swan}" ]] && [[ "$(ls "${dst_swan}" | wc -l)" -eq 340 ]] \
      && same_size "${src_swan}/BCEast_1.txt" "${dst_swan}/BCEast_1.txt"; then
      echo "swan skip ${day}"
    else
      echo "swan copy ${day}"
      copy_tree "${src_swan}" "${dst_swan}"
      [[ "$(ls "${dst_swan}" | wc -l)" -eq 340 ]] || die "FT2 swan_bcs incomplete after copy ${day}"
    fi
  fi
  day=$(date -d "${day} +1 day" +%Y%m%d)
done

# FT2 era5_20160101 currently has surface files from the 2016 download and no
# pressure-level files. WPS padding needs the complete CLS day.
src_era5="${CLS}/era5/era5_20160101"
dst_era5="${FT2_IN}/era5/era5_20160101"
[[ -d "${src_era5}" ]] || die "CLS era5 missing 20160101"
era5_complete "${src_era5}" || die "CLS era5 incomplete 20160101"
if era5_complete "${dst_era5}" \
  && same_size "${src_era5}/era5_surface_part1.grib" "${dst_era5}/era5_surface_part1.grib" \
  && same_size "${src_era5}/era5_pl_part1.grib" "${dst_era5}/era5_pl_part1.grib"; then
  echo "era5 skip 20160101"
else
  echo "era5 copy 20160101"
  copy_tree "${src_era5}" "${dst_era5}"
  era5_complete "${dst_era5}" || die "FT2 era5 incomplete after copy 20160101"
fi

for day in 20151231 20160101; do
  src_waves="${CLS}/era5_waves/era5_${day}"
  dst_waves="${FT2_IN}/era5_waves/era5_${day}"
  [[ -d "${src_waves}" ]] || die "CLS era5_waves missing ${day}"
  waves_complete "${src_waves}" || die "CLS era5_waves incomplete ${day}"
  if waves_complete "${dst_waves}" \
    && same_size "${src_waves}/era5_waves_part1.grib" "${dst_waves}/era5_waves_part1.grib"; then
    echo "waves skip ${day}"
  else
    echo "waves copy ${day}"
    copy_tree "${src_waves}" "${dst_waves}"
    waves_complete "${dst_waves}" || die "FT2 era5_waves incomplete after copy ${day}"
  fi
done

# Keep existing 20150701; require 20160101 complete after the CLS fill.
era5_complete "${FT2_IN}/era5/era5_20150701" || die "FT2 era5_20150701 incomplete"
era5_complete "${FT2_IN}/era5/era5_20160101" || die "FT2 era5_20160101 incomplete"
[[ -d "${FT2_IN}/swan_bcs/era5_20150701" ]] || die "FT2 swan_bcs era5_20150701 missing"
[[ "$(ls "${FT2_IN}/swan_bcs/era5_20150701" | wc -l)" -eq 340 ]] || die "FT2 swan_bcs era5_20150701 count != 340"

sample=20150715
if find "${FT2_IN}/era5/era5_${sample}" "${FT2_IN}/swan_bcs/era5_${sample}" -type l 2>/dev/null | grep -q .; then
  die "symlink found in staged forcing sample ${sample}"
fi
echo "copy summary era5_copied=${copied} era5_skipped=${skipped}"
echo "STAGE_FORCING_COPY_OK"
df_gate "after_copy"

banner "STAGE wps: 20150702..20151231 on DEV1"
stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
  --start 20150702 --end 20151231 \
  --stage wps \
  --partition DEV1 \
  --wait \
  -v

day=20150701
while [[ "${day}" -le 20160101 ]]; do
  real_dir="${WPS_RUN_DIR}/era5_${day}/real"
  for name in wrfinput_d01 wrfbdy_d01 wrflowinp_d01; do
    [[ -f "${real_dir}/${name}" ]] || die "missing ${real_dir}/${name}"
    [[ ! -L "${real_dir}/${name}" ]] || die "symlink ${real_dir}/${name}"
  done
  echo "wps real OK ${day}"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "STAGE_WPS_OK"
df_gate "after_wps"

banner "STAGE swan: 20151231 and padding 20160101"
stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
  --start 20151231 --end 20151231 \
  --stage swan \
  --partition DEV1 \
  --wait \
  -v

day=20150701
while [[ "${day}" -le 20160101 ]]; do
  swan_dir="${FT2_IN}/swan_bcs/era5_${day}"
  [[ -d "${swan_dir}" ]] || die "missing swan_bcs ${swan_dir}"
  swan_n=$(ls "${swan_dir}" | wc -l)
  [[ "${swan_n}" -eq 340 ]] || die "swan_bcs ${day} count ${swan_n} != 340"
  echo "swan OK ${day}"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "STAGE_SWAN_OK"

banner "STAGE glorys wait"
if ! wait "${GLORYS_PID}"; then
  echo "WARN: glorys wrapper wait returned non-zero"
fi
glorys_rc=$(awk -F= '/^GLORYS_RC=/{print $2}' "${GLORYS_LOG}" | tail -n 1)
echo "glorys_rc=${glorys_rc:-unknown}"
[[ "${glorys_rc}" == "0" ]] || die "GLORYS download failed rc=${glorys_rc:-unknown}; see ${GLORYS_LOG}"

day=20150702
while [[ "${day}" -le 20160101 ]]; do
  iso=$(date -d "${day}" +%Y-%m-%d)
  gfile="${FT2_IN}/mercator/GLORYS_Reanalysis_LO_${iso}T00:00:00.nc"
  [[ -f "${gfile}" ]] || die "missing GLORYS ${gfile}"
  [[ "$(stat -c%s "${gfile}")" -gt 1000000 ]] || die "GLORYS too small ${gfile}"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "STAGE_GLORYS_OK"
df_gate "after_glorys"

banner "STAGE roms: continuing forcing 20150702..20151231"
stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
  --start 20150702 --end 20151231 \
  --stage roms \
  --partition DEV1 \
  --wait \
  -v

day=20150701
while [[ "${day}" -le 20160101 ]]; do
  for f in ocean_clm.nc ocean_bry.nc; do
    path="${ROMS_FORCING}/f${day}/ocnG/${f}"
    [[ -f "${path}" ]] || die "missing ROMS forcing ${path}"
  done
  echo "roms forcing OK ${day}"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "STAGE_ROMS_OK"
echo "JULDEC2015_FORCING_OK"
banner "July-December 2015 staging finished"
