#!/bin/bash
#SBATCH --job-name=jan2015_w1_cls
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=4
#SBATCH --mem=8G
#SBATCH --time=72:00:00
#SBATCH --partition=DEV1
#SBATCH --output=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/jan2015_w1_cls_align_slurm_%j.out
#SBATCH --error=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/jan2015_w1_cls_align_slurm_%j.out

set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

STAMP="${IHT_JAN2015_W1_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG_DIR="${HOME}/inacawo-iht/logs/hindcast"
LOG="${IHT_JAN2015_W1_LOG:-${LOG_DIR}/jan2015_w1_cls_align_${STAMP}.log}"
mkdir -p "${LOG_DIR}"
export IHT_JAN2015_W1_STAMP="${STAMP}"
export IHT_JAN2015_W1_LOG="${LOG}"
ln -sfn "${LOG}" "${LOG_DIR}/jan2015_w1_cls_align_latest.log"

echo "Unified log: ${LOG}"
echo "Slurm job: ${SLURM_JOB_ID:-none}"
bash "${HOME}/inacawo-iht/logs/hindcast/run_jan2015_w1_cls_align.sh" 2>&1 | tee -a "${LOG}"
