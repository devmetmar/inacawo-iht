#!/bin/bash
# Wait for July-December forcing gate, then submit three chained DEV1 jobs.
# Runs in tmux; does not wait on the 2016-2025 download.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_JULDEC2015_SUBMIT_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_JULDEC2015_SUBMIT_LOG:-${LOG_DIR}/juldec2015_submit_${STAMP}.log}"
STAGE_LOG="${LOG_DIR}/juldec2015_stage_latest.log"
SBATCH="${LOG_DIR}/run_2015_range_cls_align.sbatch"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/juldec2015_submit_latest.log"
exec > >(tee -a "${LOG}") 2>&1

die() {
  echo "ERROR: [$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*" >&2
  exit 1
}

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] waiting for JULDEC2015_FORCING_OK"
echo "stage_log=${STAGE_LOG}"
echo "submit_log=${LOG}"

while true; do
  if [[ -f "${STAGE_LOG}" ]] && grep -q 'JULDEC2015_FORCING_OK' "${STAGE_LOG}"; then
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] forcing gate found"
    break
  fi
  if ! pgrep -f '/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/run_juldec2015_stage.sh' >/dev/null; then
    if [[ -f "${STAGE_LOG}" ]] && grep -q 'JULDEC2015_FORCING_OK' "${STAGE_LOG}"; then
      break
    fi
    die "staging process exited before JULDEC2015_FORCING_OK"
  fi
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] staging still running; last stage line:"
  tail -n 1 "${STAGE_LOG}" || true
  sleep 60
done

[[ -x "${SBATCH}" || -f "${SBATCH}" ]] || die "missing ${SBATCH}"
avail_t=$(df -B1 /scratch | awk 'NR==2 {printf "%d", $4/1024/1024/1024/1024}')
echo "[df_gate] /scratch avail_TiB=${avail_t} min=40"
[[ "${avail_t}" -ge 40 ]] || die "/scratch avail ${avail_t} TiB < 40 TiB"

JOB1=$(sbatch --parsable \
  --job-name=jul_aug_2015 \
  --export=ALL,RUN_LABEL=jul_aug_2015,PRIOR_DAY=20150630,RERUN_START=20150701,RERUN_END=20150831 \
  "${SBATCH}")
echo "JOB1=${JOB1} jul_aug_2015"

JOB2=$(sbatch --parsable \
  --job-name=sep_oct_2015 \
  --dependency=afterok:${JOB1} \
  --export=ALL,RUN_LABEL=sep_oct_2015,PRIOR_DAY=20150831,RERUN_START=20150901,RERUN_END=20151031 \
  "${SBATCH}")
echo "JOB2=${JOB2} sep_oct_2015 afterok:${JOB1}"

JOB3=$(sbatch --parsable \
  --job-name=nov_dec_2015 \
  --dependency=afterok:${JOB2} \
  --export=ALL,RUN_LABEL=nov_dec_2015,PRIOR_DAY=20151031,RERUN_START=20151101,RERUN_END=20151231 \
  "${SBATCH}")
echo "JOB3=${JOB3} nov_dec_2015 afterok:${JOB2}"
echo "JULDEC2015_JOBS_SUBMITTED ${JOB1} ${JOB2} ${JOB3}"
squeue -u "${USER}" -o '%.18i %.9P %.20j %.8T %.10M %R'
