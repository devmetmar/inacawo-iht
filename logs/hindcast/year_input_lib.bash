# Shared helpers for 2017-2026 input download/preprocess.
# 2016 dates and products are an exclusion zone.

year_pad_end() {
  date -d "${1}1231 +1 day" +%Y%m%d
}

year_start() {
  echo "${1}0101"
}

year_hindcast_end() {
  echo "${1}1231"
}

assert_year_in_campaign() {
  local y="$1"
  [[ "${y}" =~ ^20(1[7-9]|2[0-6])$ ]] || {
    echo "ERROR: year ${y} outside 2017-2026 campaign" >&2
    return 1
  }
}

assert_not_2016_day() {
  local day="$1"
  if [[ "${day}" -ge 20160101 && "${day}" -le 20161231 ]]; then
    echo "ERROR: refusing 2016 day ${day}" >&2
    return 1
  fi
}

assert_ft2_path() {
  local p="$1"
  case "${p}" in
    /scratch/cawohdcst_ft2/*|/home/cawohdcst_ft2/*) ;;
    *)
      echo "ERROR: refusing non-ft2 path: ${p}" >&2
      return 1
      ;;
  esac
}

era5_sfc_ok() {
  local dir="${CAWO_INPUT}/era5/era5_${1}"
  local f
  for f in era5_surface_part1.grib era5_surface_part2.grib; do
    [[ -f "${dir}/${f}" && "$(stat -c%s "${dir}/${f}")" -gt 1000 ]] || return 1
  done
}

era5_pl_ok() {
  local dir="${CAWO_INPUT}/era5/era5_${1}"
  local f
  for f in era5_pl_part1.grib era5_pl_part2.grib; do
    [[ -f "${dir}/${f}" && "$(stat -c%s "${dir}/${f}")" -gt 1000 ]] || return 1
  done
}

era5_waves_ok() {
  local dir="${CAWO_INPUT}/era5_waves/era5_${1}"
  local f
  for f in era5_waves_part1.grib era5_waves_part2.grib; do
    [[ -f "${dir}/${f}" && "$(stat -c%s "${dir}/${f}")" -gt 1000 ]] || return 1
  done
}

glorys_ok() {
  local iso gfile
  iso="$(date -d "${1}" +%Y-%m-%d)"
  gfile="${CAWO_INPUT}/mercator/GLORYS_Reanalysis_LO_${iso}T00:00:00.nc"
  [[ -f "${gfile}" && "$(stat -c%s "${gfile}")" -gt 1000000 ]]
}

real_ok() {
  local r="${WPS_RUN_DIR}/era5_${1}/real"
  local n
  for n in wrfinput_d01 wrfbdy_d01 wrflowinp_d01; do
    [[ -f "${r}/${n}" && ! -L "${r}/${n}" ]] || return 1
  done
}

swan_ok() {
  local d="${CAWO_INPUT}/swan_bcs/era5_${1}"
  [[ -d "${d}" ]] || return 1
  [[ "$(ls "${d}" | wc -l)" -eq 340 ]]
}

roms_ok() {
  local g="${ROMS_FORCING}/f${1}/ocnG"
  [[ -f "${g}/ocean_clm.nc" && -f "${g}/ocean_bry.nc" ]]
}

next_campaign_day() {
  local day="$1"
  local nxt
  nxt="$(date -d "${day} +1 day" +%Y%m%d)" || return 1
  [[ "${nxt}" =~ ^[0-9]{8}$ ]] || return 1
  echo "${nxt}"
}

count_year_product() {
  local year="$1" kind="$2"
  local day end n=0 total=0
  local start
  start="$(year_start "${year}")"
  end="$(year_pad_end "${year}")"
  day="${start}"
  while [[ "${day}" -le "${end}" ]]; do
    total=$((total + 1))
    case "${kind}" in
      sfc) era5_sfc_ok "${day}" && n=$((n + 1)) ;;
      pl) era5_pl_ok "${day}" && n=$((n + 1)) ;;
      waves) era5_waves_ok "${day}" && n=$((n + 1)) ;;
      glorys) glorys_ok "${day}" && n=$((n + 1)) ;;
      real) real_ok "${day}" && n=$((n + 1)) ;;
      swan) swan_ok "${day}" && n=$((n + 1)) ;;
      roms) roms_ok "${day}" && n=$((n + 1)) ;;
      *) return 1 ;;
    esac
    day="$(next_campaign_day "${day}")" || return 1
  done
  echo "${n}/${total}"
}

year_product_complete() {
  local year="$1" kind="$2"
  local got
  got="$(count_year_product "${year}" "${kind}")" || return 1
  [[ "${got}" =~ ^[0-9]+/[0-9]+$ ]] || return 1
  [[ "${got}" == "${got%/*}/${got%/*}" ]]
}

prune_wps_intermediates() {
  local day="$1"
  assert_not_2016_day "${day}" || return 1
  assert_ft2_path "${WPS_RUN_DIR}/era5_${day}" || return 1
  real_ok "${day}" || return 1
  local sub
  for sub in metgrid ungrib; do
    if [[ -d "${WPS_RUN_DIR}/era5_${day}/${sub}" ]]; then
      rm -rf "${WPS_RUN_DIR}/era5_${day}/${sub}"
      echo "pruned wps ${day}/${sub}"
    fi
  done
}

prune_year_wps() {
  local year="$1"
  local day end
  day="$(year_start "${year}")"
  end="$(year_pad_end "${year}")"
  while [[ "${day}" -le "${end}" ]]; do
    if real_ok "${day}"; then
      prune_wps_intermediates "${day}" || true
    fi
    day="$(next_campaign_day "${day}")" || return 1
  done
}
