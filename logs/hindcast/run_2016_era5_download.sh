#!/bin/bash
# Download ERA5 pressure-level and waves for 2016 + 20170101 padding.
# Surface files already complete: do not request era5-sfc, do not --overwrite.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_2016_ERA5_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_2016_ERA5_LOG:-${LOG_DIR}/y2016_era5_${STAMP}.log}"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y2016_era5_latest.log"
exec > >(tee -a "${LOG}") 2>&1

die() { echo "ERROR: [$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*" >&2; exit 1; }

era5_pl_complete() {
  local dir="$1"
  local f
  for f in era5_pl_part1.grib era5_pl_part2.grib; do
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

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2016 ERA5 PL+waves download start"
echo "log=${LOG}"
cd "${WORK_BASE}"
set --
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

avail_t=$(df -B1 /scratch | awk 'NR==2 {printf "%d", $4/1024/1024/1024/1024}')
echo "[df_gate] /scratch avail_TiB=${avail_t} min=40"
[[ "${avail_t}" -ge 40 ]] || die "/scratch avail ${avail_t} TiB < 40 TiB"

# Only the remaining PL gap (20160811). Skip logic will not overwrite valid parts.
stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
  --start 20160811 --end 20160811 \
  --stage era5-pl \
  --jobs 1 \
  --wait \
  -v

day=20160101
while [[ "${day}" -le 20170101 ]]; do
  era5_pl_complete "${CAWO_INPUT}/era5/era5_${day}" || die "ERA5 PL incomplete ${day}"
  waves_complete "${CAWO_INPUT}/era5_waves/era5_${day}" || die "ERA5 waves incomplete ${day}"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "ERA5_2016_DOWNLOAD_OK"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2016 ERA5 PL+waves download finished"
