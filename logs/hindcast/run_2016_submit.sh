#!/bin/bash
# SUPERSEDED by run_2016_chunk_pipeline.sh (four 3-month chunks).
# Do not wait for year-level 2016_FORCING_OK; that delays Q1 hindcast.
# Wait for 2016_FORCING_OK, then submit six chained DEV1 CLS-aligned jobs.
# Warm start from 20151231. Leap year: jan_feb ends 20160229.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_2016_SUBMIT_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_2016_SUBMIT_LOG:-${LOG_DIR}/y2016_submit_${STAMP}.log}"
STAGE_LOG="${LOG_DIR}/y2016_stage_latest.log"
SBATCH="${LOG_DIR}/run_2015_range_cls_align.sbatch"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/y2016_submit_latest.log"
exec > >(tee -a "${LOG}") 2>&1

die() {
  echo "ERROR: [$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*" >&2
  exit 1
}

# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/year_scratch_gate.bash"

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] waiting for 2016_FORCING_OK"
echo "stage_log=${STAGE_LOG}"
echo "submit_log=${LOG}"

while true; do
  if [[ -f "${STAGE_LOG}" ]] && grep -q '2016_FORCING_OK' "${STAGE_LOG}"; then
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] forcing gate found"
    break
  fi
  if ! pgrep -f '/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/run_2016_stage.sh' >/dev/null; then
    if [[ -f "${STAGE_LOG}" ]] && grep -q '2016_FORCING_OK' "${STAGE_LOG}"; then
      break
    fi
    die "staging process exited before 2016_FORCING_OK"
  fi
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] staging still running; last stage line:"
  tail -n 1 "${STAGE_LOG}" || true
  sleep 60
done

[[ -f "${SBATCH}" ]] || die "missing ${SBATCH}"
year_scratch_gate "$(year_days_inclusive 20160101 20161231)"

JOB1=$(sbatch --parsable \
  --job-name=jan_feb_2016 \
  --export=ALL,RUN_LABEL=jan_feb_2016,PRIOR_DAY=20151231,RERUN_START=20160101,RERUN_END=20160229 \
  "${SBATCH}")
echo "JOB1=${JOB1} jan_feb_2016"

JOB2=$(sbatch --parsable \
  --job-name=mar_apr_2016 \
  --dependency=afterok:${JOB1} \
  --export=ALL,RUN_LABEL=mar_apr_2016,PRIOR_DAY=20160229,RERUN_START=20160301,RERUN_END=20160430 \
  "${SBATCH}")
echo "JOB2=${JOB2} mar_apr_2016 afterok:${JOB1}"

JOB3=$(sbatch --parsable \
  --job-name=may_jun_2016 \
  --dependency=afterok:${JOB2} \
  --export=ALL,RUN_LABEL=may_jun_2016,PRIOR_DAY=20160430,RERUN_START=20160501,RERUN_END=20160630 \
  "${SBATCH}")
echo "JOB3=${JOB3} may_jun_2016 afterok:${JOB2}"

JOB4=$(sbatch --parsable \
  --job-name=jul_aug_2016 \
  --dependency=afterok:${JOB3} \
  --export=ALL,RUN_LABEL=jul_aug_2016,PRIOR_DAY=20160630,RERUN_START=20160701,RERUN_END=20160831 \
  "${SBATCH}")
echo "JOB4=${JOB4} jul_aug_2016 afterok:${JOB3}"

JOB5=$(sbatch --parsable \
  --job-name=sep_oct_2016 \
  --dependency=afterok:${JOB4} \
  --export=ALL,RUN_LABEL=sep_oct_2016,PRIOR_DAY=20160831,RERUN_START=20160901,RERUN_END=20161031 \
  "${SBATCH}")
echo "JOB5=${JOB5} sep_oct_2016 afterok:${JOB4}"

JOB6=$(sbatch --parsable \
  --job-name=nov_dec_2016 \
  --dependency=afterok:${JOB5} \
  --export=ALL,RUN_LABEL=nov_dec_2016,PRIOR_DAY=20161031,RERUN_START=20161101,RERUN_END=20161231 \
  "${SBATCH}")
echo "JOB6=${JOB6} nov_dec_2016 afterok:${JOB5}"
echo "Y2016_JOBS_SUBMITTED ${JOB1} ${JOB2} ${JOB3} ${JOB4} ${JOB5} ${JOB6}"
squeue -u "${USER}" -o '%.18i %.9P %.20j %.8T %.10M %R'
