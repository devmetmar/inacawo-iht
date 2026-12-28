#!/bin/bash
# Submit per-day COAWST 3-way Slurm jobs under $CAWO_HINDCAST_RUN/fYYYYMMDD.
# Dates: prefer IHT_START_DATE_ISO / IHT_END_DATE_ISO (or YYYYMMDD IHT_*).
# Optional: IHT_SLURM_PARTITION, IHT_WAIT_JOBS (1=wait DONE+scancel, 0=submit only),
#           IHT_SBATCH_JOBS_FILE (append job IDs for parent scancel).
#
set -euo pipefail

# InaCAWO portable env + hindcast conda (skip if already loaded by entrypoint)
if [[ -z "${CAWO_HINDCAST_RUN:-}" ]]; then
  if [[ -f "${HOME}/inacawo-iht/setup_env.bash" ]]; then
    # shellcheck disable=SC1091
    source "${HOME}/inacawo-iht/setup_env.bash"
  elif [[ -n "${WORK_BASE:-}" && -f "${WORK_BASE}/setup_env.bash" ]]; then
    # shellcheck disable=SC1091
    source "${WORK_BASE}/setup_env.bash"
  else
    echo "ERROR: missing setup_env.bash" >&2
    exit 1
  fi
fi

# Dates: IHT_* preferred; fallback for manual runs
if [[ -n "${IHT_START_DATE_ISO:-}" && -n "${IHT_END_DATE_ISO:-}" ]]; then
  start_date="${IHT_START_DATE_ISO}"
  end_date="${IHT_END_DATE_ISO}"
elif [[ -n "${IHT_START_DATE:-}" && -n "${IHT_END_DATE:-}" ]]; then
  start_date="$(date -d "${IHT_START_DATE}" +%Y-%m-%d)"
  end_date="$(date -d "${IHT_END_DATE}" +%Y-%m-%d)"
else
  start_date="1995-01-02"
  end_date="1995-01-05"
fi

WAIT_JOBS="${IHT_WAIT_JOBS:-1}"
# Do not hammer HDCAST every 30s: prep for D+D+1 ocnG can take hours.
RETRY_SLEEP="${IHT_HDCST_RETRY_SLEEP:-300}"

_ocng_pair_ready() {
  local d="$1" pad
  pad=$(date -d "${d} +1 day" +%Y%m%d)
  [[ -f "${ROMS_FORCING}/f${d}/ocnG/ocean_clm.nc" && -f "${ROMS_FORCING}/f${d}/ocnG/ocean_bry.nc" ]] \
    && [[ -f "${ROMS_FORCING}/f${pad}/ocnG/ocean_clm.nc" && -f "${ROMS_FORCING}/f${pad}/ocnG/ocean_bry.nc" ]]
}

# Block until D and D+1 ocnG exist. Preprocess may still be running.
_wait_ocng_pair() {
  local d="$1"
  while ! _ocng_pair_ready "${d}"; do
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] wait ocnG ${d}+pad before HDCST (${RETRY_SLEEP}s)"
    sleep "${RETRY_SLEEP}"
  done
}

# Always pick a partition (entrypoint usually already set IHT_SLURM_PARTITION).
# Manual runs of this script alone still get HDCAST→DEV1 auto-fallback.
if [[ -z "${IHT_SLURM_PARTITION:-}" ]]; then
  _iht_root="${WORK_BASE:-${HOME}/inacawo-iht}"
  if [[ -f "${_iht_root}/src/slurm_partition.bash" ]]; then
    # shellcheck source=../src/slurm_partition.bash
    source "${_iht_root}/src/slurm_partition.bash"
    PARTITION_ARG=""
    _iht_resolve_slurm_partition
    _iht_log_slurm_partition "[submit_days]"
  else
    echo "ERROR: IHT_SLURM_PARTITION unset and ${_iht_root}/src/slurm_partition.bash missing" >&2
    exit 1
  fi
fi
_SBATCH_EXTRA=(--partition="${IHT_SLURM_PARTITION}")
echo "[submit_days] partition=${IHT_SLURM_PARTITION}"

_record_job() {
  local jid="$1"
  if [[ -n "${IHT_SBATCH_JOBS_FILE:-}" ]]; then
    echo "${jid}" >>"${IHT_SBATCH_JOBS_FILE}"
  fi
}

current_date=$start_date

while [[ $(date -d "$current_date" +%s) -le $(date -d "$end_date" +%s) ]]; do
  folder_date=$(date -d "$current_date" +%Y%m%d)

  run_dir="$CAWO_HINDCAST_RUN/f$folder_date"
  out_dir="$CAWO_OUTPUT/f$folder_date"

  echo "===================================="
  echo "Running date: $folder_date"
  echo "Run dir: $run_dir"
  echo "===================================="

  cd "$run_dir" || exit 1

  mkdir -p "$out_dir"

  sync
  sleep 2

  if [[ ! -f slurm_run_cawo_3way_hdcst.bash ]]; then
    echo "ERROR: missing slurm_run_cawo_3way_hdcst.bash in ${run_dir} (run copy stage first)" >&2
    exit 1
  fi

  if [[ "${WAIT_JOBS}" -eq 0 ]]; then
    jobid=$(sbatch "${_SBATCH_EXTRA[@]}" slurm_run_cawo_3way_hdcst.bash | awk '{print $4}')
    echo "Job submitted: $jobid"
    echo "[submit_days] slurm log → ${run_dir}/log_run_${jobid}.out"
    _record_job "$jobid"
    current_date=$(date -d "$current_date + 1 day" +%Y-%m-%d)
    continue
  fi

  # Retry the same calendar day. One MPI SIGKILL must not abort the year.
  # Never resubmit until D+D+1 ocnG is on disk; gap is minutes, not 30s.
  retries="${IHT_HDCST_RETRIES:-5}"
  attempt=0
  day_ok=0
  while [[ "${attempt}" -lt "${retries}" ]]; do
    _wait_ocng_pair "${folder_date}"
    attempt=$((attempt + 1))
    jobid=$(sbatch "${_SBATCH_EXTRA[@]}" slurm_run_cawo_3way_hdcst.bash | awk '{print $4}')
    [[ -n "${jobid}" ]] || { echo "ERROR: sbatch returned empty job id" >&2; sleep 30; continue; }
    log_file="${run_dir}/log_run_${jobid}.out"
    echo "Job submitted: $jobid (attempt ${attempt}/${retries})"
    echo "[submit_days] slurm log → ${log_file}"
    _record_job "$jobid"

    status=0
    while [[ $status -eq 0 ]]; do
      sleep 10
      if [[ -f $log_file ]]; then
        status=$(grep -c "ROMS/TOMS: DONE" "$log_file" 2>/dev/null || true)
      fi
      if ! squeue -j "$jobid" -h 2>/dev/null | grep -q .; then
        if [[ -f $log_file ]]; then
          status=$(grep -c "ROMS/TOMS: DONE" "$log_file" 2>/dev/null || true)
        fi
        break
      fi
    done

    if [[ $status -gt 0 ]]; then
      if squeue -j "$jobid" -h 2>/dev/null | grep -q .; then
        echo "DONE detected for $folder_date — scancel job $jobid now (avoid finalize hang)"
        scancel "$jobid" 2>/dev/null || true
      else
        echo "DONE detected for $folder_date; job $jobid already left queue"
      fi
      while squeue -j "$jobid" -h 2>/dev/null | grep -q .; do
        sleep 5
      done
      echo "Job $jobid finished."
      day_ok=1
      break
    fi

    echo "WARN: job $jobid left queue without ROMS/TOMS: DONE (attempt ${attempt}/${retries})" >&2
    if [[ -f $log_file ]]; then
      tail -20 "$log_file" >&2 || true
    fi
    scancel "$jobid" 2>/dev/null || true
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] cooldown ${RETRY_SLEEP}s then wait ocnG before retry"
    sleep "${RETRY_SLEEP}"
  done
  if [[ "${day_ok}" -ne 1 ]]; then
    echo "ERROR: $folder_date failed after ${retries} HDCST attempts" >&2
    exit 1
  fi

  current_date=$(date -d "$current_date + 1 day" +%Y-%m-%d)
done

rm -f PRINT*
