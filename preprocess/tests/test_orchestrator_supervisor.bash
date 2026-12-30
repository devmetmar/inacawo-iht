#!/bin/bash
# Supervisor, live-job attach, and signal tests for the 2017-2025 orchestrator.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="${ROOT}/preprocess/slurm_robust.bash"
CAMP="${ROOT}/logs/hindcast/campaign_guard.bash"
SUP="${ROOT}/logs/hindcast/run_2017_2025_supervisor.sh"
PRE="${ROOT}/preprocess/run_preprocess.bash"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

WORKDIR="$(mktemp -d)"
trap 'rm -rf "${WORKDIR}"' EXIT
MOCKBIN="${WORKDIR}/bin"
mkdir -p "${MOCKBIN}"
export PATH="${MOCKBIN}:/usr/bin:/bin"
export IHT_SLURM_POLL=0
export IHT_SLURM_QUERY_TRIES=3
export IHT_SLURM_QUERY_SLEEP=0
export IHT_SACCT_SETTLE=0
export IHT_SLURM_WAIT_MAX_UNAVAILABLE=4
export IHT_SUPERVISOR_SLEEP=0
export IHT_SUPERVISOR_MAX_LOOPS=6
export IHT_SCRATCH_GATE_TRIES=1
export IHT_SUPERVISOR_KEEP_PATH=1
export IHT_SLURM_UP_SLEEP=0

cat > "${MOCKBIN}/squeue" <<'EOF'
#!/bin/bash
calls_file="${MOCK_STATE}/squeue.calls"
n=0
[[ -f "${calls_file}" ]] && n="$(cat "${calls_file}")"
n=$((n + 1))
echo "${n}" > "${calls_file}"
mode="$(cat "${MOCK_STATE}/squeue.mode")"
# Comment listing: squeue -u USER -h -o '%A|%k|%T'
if [[ "$*" == *"%A|%k"* || "$*" == *"%k"* ]]; then
  case "${mode}" in
    down|refused)
      echo "slurm_load_jobs error: Unable to contact slurm controller (connect failure)" >&2
      exit 1
      ;;
    comments)
      cat "${MOCK_STATE}/squeue.comments"
      exit 0
      ;;
    *)
      exit 0
      ;;
  esac
fi
case "${mode}" in
  down)
    echo "slurm_load_jobs error: Unable to contact slurm controller (connect failure)" >&2
    exit 1
    ;;
  refused)
    echo "squeue: error: connect: Connection refused" >&2
    exit 1
    ;;
  running)
    echo RUNNING
    exit 0
    ;;
  gone)
    echo "slurm_load_jobs error: Invalid job id specified" >&2
    exit 1
    ;;
  *)
    echo "unknown squeue mode ${mode}" >&2
    exit 2
    ;;
esac
EOF

cat > "${MOCKBIN}/sacct" <<'EOF'
#!/bin/bash
mode="$(cat "${MOCK_STATE}/sacct.mode")"
case "${mode}" in
  completed) echo COMPLETED; exit 0 ;;
  cancelled_by)
    echo "CANCELLED by 10064"
    exit 0
    ;;
  *) echo COMPLETED; exit 0 ;;
esac
EOF

cat > "${MOCKBIN}/scontrol" <<'EOF'
#!/bin/bash
if [[ "${1:-}" == "ping" ]]; then
  if [[ -f "${MOCK_STATE}/slurm.down" ]]; then
    echo "Slurmctld(primary) at slurmvip is DOWN" >&2
    exit 1
  fi
  echo "Slurmctld(primary) at slurmvip is UP"
  exit 0
fi
exit 0
EOF

cat > "${MOCKBIN}/df" <<'EOF'
#!/bin/bash
use="$(cat "${MOCK_STATE}/scratch.use" 2>/dev/null || echo 90)"
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/scratch 100 90 10 ${use}% /scratch"
EOF

chmod +x "${MOCKBIN}/squeue" "${MOCKBIN}/sacct" "${MOCKBIN}/scontrol" "${MOCKBIN}/df"

reset_mock() {
  export MOCK_STATE="${WORKDIR}/state"
  rm -rf "${MOCK_STATE}"
  mkdir -p "${MOCK_STATE}"
  echo 90 > "${MOCK_STATE}/scratch.use"
}

[[ -f "${LIB}" ]] || fail "missing ${LIB}"
# shellcheck disable=SC1090
source "${LIB}"
[[ -f "${CAMP}" ]] || fail "missing ${CAMP}"
# shellcheck disable=SC1090
source "${CAMP}"

# 1. Connection refused is a controller outage, not a finished job.
reset_mock
echo refused > "${MOCK_STATE}/squeue.mode"
st="$(_iht_squeue_job_status 111 || true)"
[[ "${st}" == "UNAVAILABLE" ]] || fail "connection refused expected UNAVAILABLE, got ${st}"
pass "connection refused is UNAVAILABLE"

# 2. sacct CANCELLED by uid is a real failure.
reset_mock
echo cancelled_by > "${MOCK_STATE}/sacct.mode"
st="$(_iht_sacct_job_status 111 || true)"
[[ "${st}" == "FAILED" ]] || fail "CANCELLED by uid expected FAILED, got ${st}"
pass "sacct CANCELLED by uid is FAILED"

# 3. Live job discovery matches date window and ignores another session's job.
reset_mock
echo comments > "${MOCK_STATE}/squeue.mode"
cat > "${MOCK_STATE}/squeue.comments" <<'EOF'
669287|iht:roms-gcawo:20160503:20160503|RUNNING
770001|iht:roms-gcawo:20170101:20180101|RUNNING
EOF
jid="$(_iht_find_live_job_by_comment "iht:roms-gcawo:20170101:20180101")"
[[ "${jid}" == "770001" ]] || fail "expected 2017 job 770001, got ${jid}"
pass "comment attach selects the matching date window"

# 4. Discovery during a controller outage must not look like 'no job'.
reset_mock
echo down > "${MOCK_STATE}/squeue.mode"
if _iht_find_live_job_by_comment "iht:real:20170101:20180101" >/dev/null; then
  fail "outage discovery reported a job or empty success"
fi
rc=0
_iht_find_live_job_by_comment "iht:real:20170101:20180101" >/dev/null || rc=$?
[[ "${rc}" -eq 2 ]] || fail "outage discovery expected rc=2, got ${rc}"
pass "comment discovery outage is unavailable"

# 5. Unbounded retry keeps going after transient failures.
reset_mock
counter="${WORKDIR}/retry.count"
echo 0 > "${counter}"
flaky() {
  local n
  n="$(cat "${counter}")"
  n=$((n + 1))
  echo "${n}" > "${counter}"
  [[ "${n}" -ge 3 ]]
}
_iht_retry_until_ok 0 flaky || fail "retry_until_ok gave up"
[[ "$(cat "${counter}")" -eq 3 ]] || fail "retry_until_ok attempts=$(cat "${counter}")"
pass "retry_until_ok survives transient failures"

# 6. Retry stops when the stop callback says so.
reset_mock
stop_now() { return 0; }
always_fail() { return 1; }
if _iht_retry_until_ok 0 always_fail stop_now; then
  fail "retry_until_ok ignored stop callback"
fi
pass "retry_until_ok honors stop callback"

# 7. Campaign signal policy keeps Slurm jobs alive.
if ! grep -q 'IHT_KEEP_SLURM_ON_EXIT' "${PRE}"; then
  fail "run_preprocess does not honor IHT_KEEP_SLURM_ON_EXIT"
fi
pass "preprocess can keep Slurm jobs on orchestrator death"

# 8. Supervisor restarts a failing campaign and stops on success.
[[ -x "${SUP}" || -f "${SUP}" ]] || fail "missing supervisor ${SUP}"
reset_mock
camp="${WORKDIR}/fake_campaign.sh"
state="${WORKDIR}/camp.state"
echo 0 > "${state}"
cat > "${camp}" <<EOF
#!/bin/bash
n=\$(cat "${state}")
n=\$((n + 1))
echo "\${n}" > "${state}"
if [[ "\${n}" -lt 3 ]]; then
  echo "fake campaign fail \${n}"
  exit 1
fi
echo "CAMPAIGN_2017_2025_INPUTS_OK"
exit 0
EOF
chmod +x "${camp}"
IHT_SUPERVISOR_CAMPAIGN="${camp}" \
IHT_SUPERVISOR_LOG="${WORKDIR}/supervisor.log" \
IHT_SUPERVISOR_LOCK="${WORKDIR}/supervisor.lock" \
IHT_SUPERVISOR_HEARTBEAT="${WORKDIR}/supervisor.hb" \
IHT_CAMPAIGN_SUCCESS_FILE="${WORKDIR}/campaign.ok" \
  bash "${SUP}" >/dev/null
[[ "$(cat "${state}")" -eq 3 ]] || fail "supervisor attempts=$(cat "${state}")"
[[ -f "${WORKDIR}/campaign.ok" ]] || fail "supervisor did not record success"
pass "supervisor restarts until campaign success"

# 9. Supervisor stops on scratch 95 and does not spin.
reset_mock
echo 95 > "${MOCK_STATE}/scratch.use"
echo 0 > "${state}"
cat > "${camp}" <<EOF
#!/bin/bash
echo ran >> "${WORKDIR}/scratch.ran"
echo "SCRATCH_95_STOP"
exit 1
EOF
chmod +x "${camp}"
if IHT_SUPERVISOR_CAMPAIGN="${camp}" \
  IHT_SUPERVISOR_LOG="${WORKDIR}/supervisor95.log" \
  IHT_SUPERVISOR_LOCK="${WORKDIR}/supervisor95.lock" \
  IHT_SUPERVISOR_HEARTBEAT="${WORKDIR}/supervisor95.hb" \
  IHT_CAMPAIGN_SUCCESS_FILE="${WORKDIR}/campaign95.ok" \
  bash "${SUP}" >/dev/null; then
  fail "supervisor succeeded despite scratch 95"
fi
[[ ! -f "${WORKDIR}/scratch.ran" ]] || fail "supervisor launched campaign at scratch 95"
pass "supervisor stops before launch when scratch is 95"

echo "ALL_SUPERVISOR_TESTS_PASSED"
