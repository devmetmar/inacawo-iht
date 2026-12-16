#!/bin/bash
#SBATCH --job-name=feb2015_tm01_resume
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=4
#SBATCH --mem=8G
#SBATCH --time=72:00:00
#SBATCH --partition=DEV1
#SBATCH --output=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/feb2015_tm01_resume_slurm_%j.out
#SBATCH --error=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/feb2015_tm01_resume_slurm_%j.out

set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

STAMP="${IHT_FEB2015_TM01_RESUME_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG_DIR="${HOME}/inacawo-iht/logs/hindcast"
LOG="${IHT_FEB2015_TM01_RESUME_LOG:-${LOG_DIR}/feb2015_tm01_resume_${STAMP}.log}"
mkdir -p "${LOG_DIR}"
export IHT_FEB2015_TM01_RESUME_STAMP="${STAMP}"
export IHT_FEB2015_TM01_RESUME_LOG="${LOG}"
ln -sfn "${LOG}" "${LOG_DIR}/feb2015_tm01_resume_latest.log"

echo "Unified log: ${LOG}"
echo "Slurm job: ${SLURM_JOB_ID:-none}"
# Tee orchestrator stdout into the unified log (script itself also echoes banners).
bash "${HOME}/inacawo-iht/logs/hindcast/run_feb2015_tm01_resume.sh" 2>&1 | tee -a "${LOG}"
