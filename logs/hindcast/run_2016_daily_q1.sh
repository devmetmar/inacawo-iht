#!/bin/bash
# Submit the single 2016 year orchestrator (Q1 skip-complete through Q4).
# One DEV1 node, off HDCAST racks. Do not pile per-day orchestrators.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
ORCH="${WORK_BASE}/logs/hindcast/run_2016_year_orchestrator.sh"
mkdir -p "${LOG_DIR}"

if squeue -u "${USER}" -n y2016 -h -o '%i' | grep -q .; then
  echo "y2016 already in queue"
  bash "${LOG_DIR}/run_2016_preprocess_ahead_submit.sh" || echo "WARN y2016pre sbatch failed"
  squeue -u "${USER}" -n y2016,y2016pre,HDCST-FT -o '%i %P %j %T %D %R'
  exit 0
fi

jid=$(sbatch --parsable \
  --job-name=y2016 \
  --chdir="${WORK_BASE}" \
  --nodes=1 --ntasks=1 --cpus-per-task=4 --mem=8G \
  --time=21-00:00:00 \
  --partition=DEV1 \
  --exclude=mdc[372-557] \
  --output="${LOG_DIR}/y2016_orch_slurm_%j.out" \
  --error="${LOG_DIR}/y2016_orch_slurm_%j.out" \
  "${ORCH}")
echo "${jid}" >"${LOG_DIR}/CHUNK_JOB_q1_2016"
echo "SUBMITTED y2016 JOB=${jid} (one orchestrator through 2016 Q4)"
bash "${LOG_DIR}/run_2016_preprocess_ahead_submit.sh" || echo "WARN y2016pre sbatch failed"
squeue -u "${USER}" -n y2016,y2016pre,HDCST-FT -o '%i %P %j %T %D %R'
