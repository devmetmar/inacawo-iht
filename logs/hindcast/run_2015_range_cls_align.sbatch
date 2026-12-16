#!/bin/bash
#SBATCH --job-name=range2015_cls
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=4
#SBATCH --mem=8G
#SBATCH --time=72:00:00
#SBATCH --partition=DEV1
#SBATCH --output=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/range2015_cls_slurm_%j.out
#SBATCH --error=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/range2015_cls_slurm_%j.out

set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

RUN_LABEL="${RUN_LABEL:-range_2015}"
STAMP="${IHT_RANGE_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG_DIR="${HOME}/inacawo-iht/logs/hindcast"
LOG="${IHT_RANGE_LOG:-${LOG_DIR}/${RUN_LABEL}_${STAMP}.log}"
mkdir -p "${LOG_DIR}"
export IHT_RANGE_STAMP="${STAMP}"
export IHT_RANGE_LOG="${LOG}"
ln -sfn "${LOG}" "${LOG_DIR}/${RUN_LABEL}_latest.log"

echo "Unified log: ${LOG}"
echo "Slurm job: ${SLURM_JOB_ID:-none}"
bash "${HOME}/inacawo-iht/logs/hindcast/run_2015_range_cls_align.sh" 2>&1 | tee -a "${LOG}"
