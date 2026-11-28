#!/bin/bash
#SBATCH --job-name=feb2015_cls
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=4
#SBATCH --mem=8G
#SBATCH --time=48:00:00
#SBATCH --partition=DEV1
# Default Slurm out; submit wrapper overrides --output/--error to the unified log.
#SBATCH --output=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/feb2015_cls_chain_slurm_%j.out
#SBATCH --error=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/feb2015_cls_chain_slurm_%j.out

set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

STAMP="${IHT_FEB2015_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG_DIR="${HOME}/inacawo-iht/logs/hindcast"
LOG="${IHT_FEB2015_LOG:-${LOG_DIR}/feb2015_cls_chain_${STAMP}.log}"
mkdir -p "${LOG_DIR}"
export IHT_FEB2015_STAMP="${STAMP}"
export IHT_FEB2015_LOG="${LOG}"
ln -sfn "${LOG}" "${LOG_DIR}/feb2015_cls_chain_latest.log"

echo "Unified log: ${LOG}"
echo "Slurm job: ${SLURM_JOB_ID:-none}"
bash "${HOME}/inacawo-iht/logs/hindcast/run_feb2015_cls_chain.sh"
