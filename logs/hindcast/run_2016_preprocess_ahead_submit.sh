#!/bin/bash
# One DEV1 waiter that only fills 2016 forcing. Independent of y2016/HDCST.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
ORCH="${WORK_BASE}/logs/hindcast/run_2016_preprocess_ahead.sh"
mkdir -p "${LOG_DIR}"

if squeue -u "${USER}" -n y2016pre -h -o '%i' | grep -q .; then
  echo "y2016pre already in queue"
  squeue -u "${USER}" -n y2016pre -o '%i %P %j %T %D %R'
  exit 0
fi

jid=$(sbatch --parsable \
  --job-name=y2016pre \
  --chdir="${WORK_BASE}" \
  --nodes=1 --ntasks=1 --cpus-per-task=2 --mem=4G \
  --time=14-00:00:00 \
  --partition=DEV1 \
  --exclude=mdc[372-557] \
  --output="${LOG_DIR}/y2016_pre_ahead_slurm_%j.out" \
  --error="${LOG_DIR}/y2016_pre_ahead_slurm_%j.out" \
  "${ORCH}")
echo "${jid}" >"${LOG_DIR}/CHUNK_JOB_y2016pre"
echo "SUBMITTED y2016pre JOB=${jid} (forcing independent of hindcast)"
squeue -u "${USER}" -n y2016pre,y2016,HDCST-FT -o '%i %P %j %T %D %R'
