#!/bin/bash
# Q1 entry: exactly one DEV1 orchestrator for the quarter. Do not sbatch
# one q1d_* job per day (DEV1 FORCE:1 = one node per job).
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
ORCH="${WORK_BASE}/logs/hindcast/run_2016_q1_orchestrator.sh"
mkdir -p "${LOG_DIR}"

if squeue -u "${USER}" -n q1_2016 -h -o '%i' | grep -q .; then
  echo "q1_2016 already in queue; not submitting another orchestrator"
  squeue -u "${USER}" -n q1_2016,HDCST-FT -o '%i %P %j %T %D %R'
  exit 0
fi

jid=$(sbatch --parsable \
  --job-name=q1_2016 \
  --nodes=1 --ntasks=1 --cpus-per-task=4 --mem=8G \
  --time=14-00:00:00 \
  --partition=DEV1 \
  --exclude=mdc[372-557] \
  --output="${LOG_DIR}/q1_2016_slurm_%j.out" \
  --error="${LOG_DIR}/q1_2016_slurm_%j.out" \
  "${ORCH}")
echo "${jid}" >"${LOG_DIR}/CHUNK_JOB_q1_2016"
echo "SUBMITTED q1_2016 JOB=${jid} (single orchestrator for remaining Q1)"
squeue -u "${USER}" -o '%i %P %j %T %D %R'
