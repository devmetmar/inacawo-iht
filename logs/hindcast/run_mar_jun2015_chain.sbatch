#!/bin/bash
#SBATCH --job-name=marjun2015
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=4
#SBATCH --mem=8G
#SBATCH --time=48:00:00
#SBATCH --partition=DEV1
# Default Slurm out; submit overrides --output/--error to the unified log.
#SBATCH --output=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/mar_jun2015_chain_slurm_%j.out
#SBATCH --error=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/mar_jun2015_chain_slurm_%j.out

set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

STAMP="${IHT_MARJUN2015_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG_DIR="${HOME}/inacawo-iht/logs/hindcast"
LOG="${IHT_MARJUN2015_LOG:-${LOG_DIR}/mar_jun2015_chain_${STAMP}.log}"
mkdir -p "${LOG_DIR}"
export IHT_MARJUN2015_STAMP="${STAMP}"
export IHT_MARJUN2015_LOG="${LOG}"
ln -sfn "${LOG}" "${LOG_DIR}/mar_jun2015_chain_latest.log"

echo "Unified log: ${LOG}"
echo "Slurm job: ${SLURM_JOB_ID:-none}"
bash "${HOME}/inacawo-iht/logs/hindcast/run_mar_jun2015_chain.sh"
