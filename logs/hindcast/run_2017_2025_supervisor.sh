#!/bin/bash
# Keep the 2017-2026 input campaign alive across transient failures.
# Stops only on campaign success or scratch Use% >= 95.
# Does not touch 2016. Does not scancel Slurm jobs on restart.
set -euo pipefail
if [[ "${IHT_SUPERVISOR_KEEP_PATH:-0}" != "1" ]]; then
  export PATH="/usr/bin:/bin:${PATH:-}"
fi
unset LD_PRELOAD || true
trap '' PIPE
trap '' HUP

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
CAMPAIGN="${IHT_SUPERVISOR_CAMPAIGN:-${LOG_DIR}/run_2017_2025_campaign.sh}"
LOG="${IHT_SUPERVISOR_LOG:-${LOG_DIR}/y2017_2025_supervisor.log}"
LOCK="${IHT_SUPERVISOR_LOCK:-${LOG_DIR}/y2017_2025_supervisor.lock}"
HEARTBEAT="${IHT_SUPERVISOR_HEARTBEAT:-${LOG_DIR}/y2017_2025_supervisor.heartbeat}"
SUCCESS="${IHT_CAMPAIGN_SUCCESS_FILE:-${LOG_DIR}/y2017_2025_campaign.ok}"
SLEEP_S="${IHT_SUPERVISOR_SLEEP:-60}"
MAX_LOOPS="${IHT_SUPERVISOR_MAX_LOOPS:-0}"

mkdir -p "${LOG_DIR}"
exec > >(tee -a "${LOG}") 2>&1

# Tests inject a mock PATH that still needs the real gate helpers.
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/scratch_use_gate.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/campaign_guard.bash"
# shellcheck disable=SC1091
source "${WORK_BASE}/preprocess/slurm_robust.bash"

_iht_campaign_lock "${LOCK}" || exit 1

echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] supervisor start campaign=${CAMPAIGN}"

loop=0
while true; do
  loop=$((loop + 1))
  _iht_heartbeat "${HEARTBEAT}"

  if [[ -f "${SUCCESS}" ]]; then
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] supervisor success marker present"
    exit 0
  fi

  if ! scratch_use_gate; then
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] supervisor stop: scratch gate"
    exit 1
  fi

  if [[ "${IHT_SUPERVISOR_SKIP_SLURM_WAIT:-0}" != "1" ]]; then
    # In tests, scontrol is mocked and returns immediately when UP.
    if ! scontrol ping 2>/dev/null | grep -q ' is UP'; then
      echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] supervisor waiting for Slurm"
      sleep "${SLEEP_S}"
      if [[ "${MAX_LOOPS}" -gt 0 && "${loop}" -ge "${MAX_LOOPS}" ]]; then
        exit 1
      fi
      continue
    fi
  fi

  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] supervisor launch campaign loop=${loop}"
  rc=0
  bash "${CAMPAIGN}" || rc=$?
  if [[ "${rc}" -eq 0 ]]; then
    date -u +%Y-%m-%dT%H:%M:%SZ > "${SUCCESS}"
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] supervisor campaign rc=0"
    exit 0
  fi

  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] supervisor campaign rc=${rc}; restart after ${SLEEP_S}s"
  if ! scratch_use_gate; then
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] supervisor stop: scratch gate"
    exit 1
  fi
  if [[ "${MAX_LOOPS}" -gt 0 && "${loop}" -ge "${MAX_LOOPS}" ]]; then
    echo "ERROR: supervisor reached max loops ${MAX_LOOPS}" >&2
    exit 1
  fi
  sleep "${SLEEP_S}"
done
