#!/bin/bash
# Read-only inventory of 2017-2025 hindcast inputs plus pad 20260101.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_INV_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_INV_LOG:-${LOG_DIR}/y2017_2025_inventory_${STAMP}.log}"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y2017_2025_inventory_latest.log"
exec > >(tee -a "${LOG}") 2>&1

cd "${WORK_BASE}"
set --
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/year_input_lib.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/scratch_use_gate.bash"

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] 2017-2025 input inventory (reported file presence)"
scratch_use_gate || true
echo "squeue:"
squeue -u "${USER}" -o '%.18i %.9P %.16j %.8T %.10M %R' || true

printf '%-6s %8s %8s %8s %8s %8s %8s %8s\n' year sfc pl waves glorys real swan roms
year=2017
while [[ "${year}" -le 2025 ]]; do
  printf '%-6s %8s %8s %8s %8s %8s %8s %8s\n' \
    "${year}" \
    "$(count_year_product "${year}" sfc)" \
    "$(count_year_product "${year}" pl)" \
    "$(count_year_product "${year}" waves)" \
    "$(count_year_product "${year}" glorys)" \
    "$(count_year_product "${year}" real)" \
    "$(count_year_product "${year}" swan)" \
    "$(count_year_product "${year}" roms)"
  year=$((year + 1))
done
echo "INVENTORY_DONE"
