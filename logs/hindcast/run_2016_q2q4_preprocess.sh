#!/bin/bash
# Q2–Q4 2016 forcing (real/SWAN/ROMS) independent of the coupler.
# Skip valid existing days. Pad through 20170101. Writable: ft2 only.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_2016_PRE_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${LOG_DIR}/y2016_q2q4_pre_${STAMP}.log"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y2016_q2q4_pre_latest.log"
exec > >(tee -a "${LOG}") 2>&1

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] Q2–Q4 preprocess start"
cd "${WORK_BASE}"
set --
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
  --start 20160402 --end 20161231 --stage real --partition DEV1 --wait -v &
rp=$!
stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
  --start 20160402 --end 20161231 --stage swan --partition DEV1 --wait -v &
sp=$!
stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
  --start 20160402 --end 20161231 --stage roms --partition DEV1 --wait -v &
op=$!
wait "${rp}"
wait "${sp}"
wait "${op}"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] Q2–Q4 preprocess finished"
