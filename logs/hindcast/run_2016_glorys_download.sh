#!/bin/bash
# Download GLORYS for 2016 hindcast days plus 20170101 padding.
# Skip valid existing files. Do not overwrite. Do not resume 2016-2025 job.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_2016_GLORYS_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_2016_GLORYS_LOG:-${LOG_DIR}/y2016_glorys_${STAMP}.log}"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y2016_glorys_latest.log"
exec > >(tee -a "${LOG}") 2>&1

die() { echo "ERROR: [$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*" >&2; exit 1; }

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2016 GLORYS download start"
echo "log=${LOG}"
cd "${WORK_BASE}"
set --
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

avail_t=$(df -B1 /scratch | awk 'NR==2 {printf "%d", $4/1024/1024/1024/1024}')
echo "[df_gate] /scratch avail_TiB=${avail_t} min=40"
[[ "${avail_t}" -ge 40 ]] || die "/scratch avail ${avail_t} TiB < 40 TiB"

stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
  --start 20160102 --end 20161231 \
  --stage glorys \
  --partition DEV1 \
  --wait \
  -v

day=20160101
while [[ "${day}" -le 20170101 ]]; do
  iso=$(date -d "${day}" +%Y-%m-%d)
  gfile="${CAWO_INPUT}/mercator/GLORYS_Reanalysis_LO_${iso}T00:00:00.nc"
  [[ -f "${gfile}" ]] || die "missing GLORYS ${gfile}"
  [[ "$(stat -c%s "${gfile}")" -gt 1000000 ]] || die "GLORYS too small ${gfile}"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "GLORYS_2016_DOWNLOAD_OK"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2016 GLORYS download finished"
