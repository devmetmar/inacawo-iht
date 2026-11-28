#!/bin/bash
#SBATCH --job-name=marjun_resum
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=4
#SBATCH --mem=8G
#SBATCH --time=48:00:00
#SBATCH --partition=DEV1
#SBATCH --output=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/mar_jun2015_chain_latest.log
#SBATCH --error=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/mar_jun2015_chain_latest.log
#SBATCH --open-mode=append

set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

LOG_DIR="${HOME}/inacawo-iht/logs/hindcast"
LOG="$(readlink -f "${LOG_DIR}/mar_jun2015_chain_latest.log" 2>/dev/null || true)"
if [[ -z "${LOG}" || ! -f "${LOG}" ]]; then
  echo "ERROR: mar_jun2015_chain_latest.log missing — submit primary chain first" >&2
  exit 1
fi

# Keep using the same stamped log file for resume-safe re-entry.
export IHT_MARJUN2015_LOG="${LOG}"
# Preserve original stamp from filename if present
base="$(basename "${LOG}" .log)"
export IHT_MARJUN2015_STAMP="${base#mar_jun2015_chain_}"

echo
echo "================================================================"
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] RESUME Mar–Jun 2015 chain (append)"
echo "================================================================"
echo "log=${LOG}"
echo "host=$(hostname) job=${SLURM_JOB_ID:-none}"

bash "${HOME}/inacawo-iht/logs/hindcast/run_mar_jun2015_chain.sh"
