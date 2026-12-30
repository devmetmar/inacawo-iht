# Robust Slurm query / wait / submit helpers.
# Controller or database outages must never look like job completion.

_iht_slurm_query_tries() {
  echo "${IHT_SLURM_QUERY_TRIES:-8}"
}

_iht_slurm_query_sleep() {
  echo "${IHT_SLURM_QUERY_SLEEP:-5}"
}

_iht_slurm_unavailable_text() {
  local text="$1"
  [[ "${text}" == *"Unable to contact slurm controller"* ]] && return 0
  [[ "${text}" == *"slurm_load_jobs error"* && "${text}" != *"Invalid job id"* ]] && return 0
  [[ "${text}" == *"Problem talking to the database"* ]] && return 0
  [[ "${text}" == *"No route to host"* ]] && return 0
  [[ "${text}" == *"Connection timed out"* ]] && return 0
  [[ "${text}" == *"Connection refused"* ]] && return 0
  [[ "${text}" == *"Unable to contact"* ]] && return 0
  [[ "${text}" == *"Unable to establish control machine"* ]] && return 0
  [[ "${text}" == *"Socket timed out"* ]] && return 0
  [[ "${text}" == *"Communication connection failure"* ]] && return 0
  [[ "${text}" == *"Temporary failure in name resolution"* ]] && return 0
  [[ "${text}" == *"getaddrinfo"* ]] && return 0
  [[ "${text}" == *"Network is unreachable"* ]] && return 0
  return 1
}

_iht_normalize_sacct_state() {
  local state="$1"
  state="${state%% by *}"
  state="$(echo "${state}" | tr -d '[:space:]')"
  echo "${state}"
}

_iht_job_comment() {
  local label="$1"
  echo "iht:${label}:${IHT_START_DATE}:${IHT_END_DATE}"
}

_iht_wait_for_slurm() {
  local sleep_s="${IHT_SLURM_UP_SLEEP:-15}"
  local out rc
  while true; do
    rc=0
    out="$(scontrol ping 2>&1)" || rc=$?
    if [[ "${rc}" -eq 0 ]] && echo "${out}" | grep -q ' is UP'; then
      return 0
    fi
    echo "[slurm] controller not ready; waiting"
    sleep "${sleep_s}"
  done
}

# Prints ACTIVE, GONE, FAILED, or UNAVAILABLE.
_iht_squeue_job_status() {
  local jid="$1"
  local tries sleep_s i out rc
  tries="$(_iht_slurm_query_tries)"
  sleep_s="$(_iht_slurm_query_sleep)"
  for ((i = 1; i <= tries; i++)); do
    rc=0
    out="$(squeue -h -j "${jid}" -o '%T' 2>&1)" || rc=$?
    if [[ "${rc}" -eq 0 ]]; then
      if [[ -z "${out//[$' \t\n']/}" ]]; then
        echo GONE
        return 0
      fi
      if echo "${out}" | grep -Eq 'PENDING|RUNNING|COMPLETING|CONFIGURING|STAGE_OUT|REQUEUED|REQUEUE_HOLD|RESIZING|SUSPENDED'; then
        echo ACTIVE
        return 0
      fi
      if echo "${out}" | grep -Eq 'FAILED|CANCELLED|TIMEOUT|NODE_FAIL|OUT_OF_MEMORY|PREEMPTED|BOOT_FAIL'; then
        echo FAILED
        return 0
      fi
      echo ACTIVE
      return 0
    fi
    if echo "${out}" | grep -q 'Invalid job id'; then
      echo GONE
      return 0
    fi
    if [[ "${i}" -lt "${tries}" ]]; then
      sleep "${sleep_s}"
      continue
    fi
    echo UNAVAILABLE
    return 1
  done
  echo UNAVAILABLE
  return 1
}

# Prints COMPLETED, FAILED, ACTIVE, EMPTY, or UNAVAILABLE.
_iht_sacct_job_status() {
  local jid="$1"
  local tries sleep_s i out rc state
  tries="$(_iht_slurm_query_tries)"
  sleep_s="$(_iht_slurm_query_sleep)"
  for ((i = 1; i <= tries; i++)); do
    rc=0
    out="$(sacct -n -X -j "${jid}" -o State --parsable2 2>&1)" || rc=$?
    if [[ "${rc}" -ne 0 ]] || _iht_slurm_unavailable_text "${out}"; then
      if [[ "${i}" -lt "${tries}" ]]; then
        sleep "${sleep_s}"
        continue
      fi
      echo UNAVAILABLE
      return 1
    fi
    local saw=0 failed=0 active=0
    while IFS= read -r state; do
      state="$(_iht_normalize_sacct_state "${state}")"
      [[ -z "${state}" ]] && continue
      saw=1
      case "${state}" in
        COMPLETED) ;;
        PENDING|RUNNING|COMPLETING|CONFIGURING|REQUEUED|REQUEUE_HOLD|RESIZING|SUSPENDED|STAGE_OUT)
          active=1
          ;;
        *)
          failed=1
          ;;
      esac
    done <<< "${out}"
    if [[ "${saw}" -eq 0 ]]; then
      echo EMPTY
      return 0
    fi
    if [[ "${failed}" -eq 1 ]]; then
      echo FAILED
      return 0
    fi
    if [[ "${active}" -eq 1 ]]; then
      echo ACTIVE
      return 0
    fi
    echo COMPLETED
    return 0
  done
  echo UNAVAILABLE
  return 1
}

# Find a live job whose comment matches this date window.
# Prints job id and returns 0 if found.
# Returns 1 if none. Returns 2 if Slurm is unavailable.
_iht_find_live_job_by_comment() {
  local want="$1"
  local tries sleep_s i out rc line jid comment state
  tries="$(_iht_slurm_query_tries)"
  sleep_s="$(_iht_slurm_query_sleep)"
  for ((i = 1; i <= tries; i++)); do
    rc=0
    out="$(squeue -u "${USER}" -h -o '%A|%k|%T' 2>&1)" || rc=$?
    if [[ "${rc}" -eq 0 ]] && ! _iht_slurm_unavailable_text "${out}"; then
      while IFS= read -r line; do
        [[ -z "${line}" ]] && continue
        jid="${line%%|*}"
        comment="${line#*|}"
        state="${comment##*|}"
        comment="${comment%|*}"
        if [[ "${comment}" == "${want}" && "${jid}" =~ ^[0-9]+$ ]]; then
          if [[ "${state}" =~ PENDING|RUNNING|COMPLETING|CONFIGURING|REQUEUED|SUSPENDED|STAGE_OUT ]]; then
            echo "${jid}"
            return 0
          fi
        fi
      done <<< "${out}"
      return 1
    fi
    if [[ "${i}" -lt "${tries}" ]]; then
      sleep "${sleep_s}"
    fi
  done
  return 2
}

_iht_wait_slurm_job() {
  local jid="$1"
  local label="${2:-${jid}}"
  local poll="${IHT_SLURM_POLL:-15}"
  local settle="${IHT_SACCT_SETTLE:-2}"
  local max_unavail="${IHT_SLURM_WAIT_MAX_UNAVAILABLE:-0}"
  local max_empty="${IHT_SACCT_EMPTY_TRIES:-20}"
  local unavail=0 empty=0
  local phase="queue"
  local qstat astat last=""

  while true; do
    if [[ "${phase}" == "queue" ]]; then
      qstat="$(_iht_squeue_job_status "${jid}" || true)"
      case "${qstat}" in
        ACTIVE)
          unavail=0
          if [[ "${last}" != "ACTIVE" ]]; then
            echo "[slurm] ${label} ${jid}: ACTIVE"
            last="ACTIVE"
          fi
          sleep "${poll}"
          ;;
        FAILED)
          echo "ERROR: ${label} job ${jid} squeue state=FAILED" >&2
          return 1
          ;;
        GONE)
          phase="acct"
          sleep "${settle}"
          ;;
        *)
          unavail=$((unavail + 1))
          echo "[slurm] ${label} ${jid}: controller unavailable; keep waiting (${unavail})"
          if [[ "${max_unavail}" -gt 0 && "${unavail}" -ge "${max_unavail}" ]]; then
            echo "ERROR: ${label} job ${jid} slurm unavailable" >&2
            return 1
          fi
          sleep "${poll}"
          ;;
      esac
      continue
    fi

    astat="$(_iht_sacct_job_status "${jid}" || true)"
    case "${astat}" in
      COMPLETED)
        echo "[slurm] ${label} ${jid}: COMPLETED"
        return 0
        ;;
      FAILED)
        echo "ERROR: ${label} job ${jid} sacct state=FAILED" >&2
        return 1
        ;;
      ACTIVE)
        echo "[slurm] ${label} ${jid}: sacct still ACTIVE; resume queue wait"
        phase="queue"
        last=""
        sleep "${poll}"
        ;;
      EMPTY)
        empty=$((empty + 1))
        echo "[slurm] ${label} ${jid}: sacct EMPTY; retry (${empty})"
        if [[ "${empty}" -ge "${max_empty}" ]]; then
          echo "ERROR: ${label} job ${jid} sacct empty after queue drain" >&2
          return 1
        fi
        sleep "${poll}"
        ;;
      *)
        unavail=$((unavail + 1))
        echo "[slurm] ${label} ${jid}: sacct ${astat}; retry (${unavail})"
        if [[ "${max_unavail}" -gt 0 && "${unavail}" -ge "${max_unavail}" ]]; then
          echo "ERROR: ${label} job ${jid} sacct unresolved (${astat})" >&2
          return 1
        fi
        sleep "${poll}"
        ;;
    esac
  done
}

_iht_sbatch_retry() {
  local tries="${IHT_SBATCH_TRIES:-5}"
  local sleep_s="${IHT_SBATCH_SLEEP:-5}"
  local i out rc jid
  for ((i = 1; i <= tries; i++)); do
    rc=0
    out="$(sbatch "$@" 2>&1)" || rc=$?
    echo "${out}" >&2
    if [[ "${rc}" -eq 0 ]]; then
      jid="$(echo "${out}" | awk '/Submitted batch job/ {print $NF}' | tail -n1)"
      if [[ "${jid}" =~ ^[0-9]+$ ]]; then
        echo "${jid}"
        return 0
      fi
      echo "ERROR: sbatch returned non-numeric job id: ${out}" >&2
      return 1
    fi
    echo "[slurm] sbatch failed attempt ${i}/${tries}" >&2
    sleep "${sleep_s}"
  done
  echo "ERROR: sbatch failed after ${tries} attempts" >&2
  return 1
}
