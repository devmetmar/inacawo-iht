# Exclusive lock, heartbeat, and retry helpers for the 2017-2025 campaign.

_iht_campaign_lock() {
  local lockfile="$1"
  mkdir -p "$(dirname "${lockfile}")"
  exec 9>"${lockfile}"
  if ! flock -n 9; then
    echo "ERROR: another campaign holds ${lockfile}" >&2
    return 1
  fi
  echo "[campaign] lock ${lockfile}"
  return 0
}

_iht_heartbeat() {
  local hb="$1"
  mkdir -p "$(dirname "${hb}")"
  date -u +%Y-%m-%dT%H:%M:%SZ > "${hb}"
}

_iht_retry() {
  local tries="$1"
  local sleep_s="$2"
  shift 2
  local i rc=0
  for ((i = 1; i <= tries; i++)); do
    rc=0
    "$@" || rc=$?
    if [[ "${rc}" -eq 0 ]]; then
      return 0
    fi
    echo "[retry] attempt ${i}/${tries} rc=${rc}: $*"
    if [[ "${i}" -lt "${tries}" ]]; then
      sleep "${sleep_s}"
    fi
  done
  return "${rc}"
}

# Retry until the command succeeds. Optional last argument is a stop function
# that returns 0 when retrying must end.
_iht_retry_until_ok() {
  local sleep_s="$1"
  shift
  local stop_fn=""
  local rc=0
  local attempt=0
  if [[ $# -ge 2 ]]; then
    local last="${!#}"
    if declare -F "${last}" >/dev/null 2>&1; then
      stop_fn="${last}"
      set -- "${@:1:$#-1}"
    fi
  fi
  while true; do
    attempt=$((attempt + 1))
    rc=0
    "$@" || rc=$?
    if [[ "${rc}" -eq 0 ]]; then
      return 0
    fi
    echo "[retry] attempt ${attempt} rc=${rc}: $*"
    if [[ -n "${stop_fn}" ]] && "${stop_fn}"; then
      return "${rc}"
    fi
    sleep "${sleep_s}"
  done
}
