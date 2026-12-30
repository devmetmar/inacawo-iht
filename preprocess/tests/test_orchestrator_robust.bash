#!/bin/bash
# Failure-mode tests for Slurm wait/submit and campaign guards.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="${ROOT}/preprocess/slurm_robust.bash"
GATE="${ROOT}/logs/hindcast/scratch_use_gate.bash"
SKIP="${ROOT}/preprocess/skip_valid_products.bash"
CAMP="${ROOT}/logs/hindcast/campaign_guard.bash"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

WORKDIR="$(mktemp -d)"
trap 'rm -rf "${WORKDIR}"' EXIT
MOCKBIN="${WORKDIR}/bin"
mkdir -p "${MOCKBIN}"
export PATH="${MOCKBIN}:/usr/bin:/bin"
export IHT_SLURM_POLL=0
export IHT_SLURM_QUERY_TRIES=4
export IHT_SLURM_QUERY_SLEEP=0
export IHT_SACCT_SETTLE=0
export IHT_SLURM_WAIT_MAX_UNAVAILABLE=6
export IHT_SBATCH_TRIES=4
export IHT_SBATCH_SLEEP=0
export IHT_SCRATCH_GATE_TRIES=1

# --- mocks ---
cat > "${MOCKBIN}/squeue" <<'EOF'
#!/bin/bash
echo "${SQUEUE_CALLS:-0}" >/dev/null
calls_file="${MOCK_STATE}/squeue.calls"
n=0
[[ -f "${calls_file}" ]] && n="$(cat "${calls_file}")"
n=$((n + 1))
echo "${n}" > "${calls_file}"
mode_file="${MOCK_STATE}/squeue.mode"
mode="$(cat "${mode_file}")"
case "${mode}" in
  down)
    echo "slurm_load_jobs error: Unable to contact slurm controller (connect failure)" >&2
    exit 1
    ;;
  down_then_running)
    if [[ "${n}" -le 2 ]]; then
      echo "slurm_load_jobs error: Unable to contact slurm controller (connect failure)" >&2
      exit 1
    fi
    echo RUNNING
    exit 0
    ;;
  running)
    echo RUNNING
    exit 0
    ;;
  pending_running)
    echo PENDING
    echo RUNNING
    exit 0
    ;;
  gone)
    echo "slurm_load_jobs error: Invalid job id specified" >&2
    exit 1
    ;;
  empty_ok)
    exit 0
    ;;
  *)
    echo "unknown squeue mode ${mode}" >&2
    exit 2
    ;;
esac
EOF

cat > "${MOCKBIN}/sacct" <<'EOF'
#!/bin/bash
calls_file="${MOCK_STATE}/sacct.calls"
n=0
[[ -f "${calls_file}" ]] && n="$(cat "${calls_file}")"
n=$((n + 1))
echo "${n}" > "${calls_file}"
mode="$(cat "${MOCK_STATE}/sacct.mode")"
case "${mode}" in
  down)
    echo "sacct: error: Problem talking to the database: No route to host" >&2
    exit 1
    ;;
  down_then_completed)
    if [[ "${n}" -le 2 ]]; then
      echo "sacct: error: Problem talking to the database: No route to host" >&2
      exit 1
    fi
    echo COMPLETED
    exit 0
    ;;
  completed)
    echo COMPLETED
    echo COMPLETED
    exit 0
    ;;
  running)
    echo RUNNING
    exit 0
    ;;
  failed)
    echo COMPLETED
    echo FAILED
    exit 0
    ;;
  empty)
    exit 0
    ;;
  *)
    echo "unknown sacct mode ${mode}" >&2
    exit 2
    ;;
esac
EOF

cat > "${MOCKBIN}/sbatch" <<'EOF'
#!/bin/bash
calls_file="${MOCK_STATE}/sbatch.calls"
n=0
[[ -f "${calls_file}" ]] && n="$(cat "${calls_file}")"
n=$((n + 1))
echo "${n}" > "${calls_file}"
mode="$(cat "${MOCK_STATE}/sbatch.mode")"
case "${mode}" in
  fail_then_ok)
    if [[ "${n}" -le 2 ]]; then
      echo "sbatch: error: Unable to contact slurm controller" >&2
      exit 1
    fi
    echo "Submitted batch job 424242"
    exit 0
    ;;
  bad_id)
    echo "Submitted batch job not-a-job"
    exit 0
    ;;
  ok)
    echo "Submitted batch job 424242"
    exit 0
    ;;
  *)
    exit 1
    ;;
esac
EOF
chmod +x "${MOCKBIN}/squeue" "${MOCKBIN}/sacct" "${MOCKBIN}/sbatch"

reset_mock() {
  export MOCK_STATE="${WORKDIR}/state"
  rm -rf "${MOCK_STATE}"
  mkdir -p "${MOCK_STATE}"
}

[[ -f "${LIB}" ]] || fail "missing ${LIB}"
# shellcheck disable=SC1090
source "${LIB}"

# 1. Controller outage must not look like a finished job.
reset_mock
echo down > "${MOCK_STATE}/squeue.mode"
if _iht_squeue_job_status 111 >/dev/null; then
  fail "squeue outage reported success"
fi
st="$(_iht_squeue_job_status 111 || true)"
[[ "${st}" == "UNAVAILABLE" ]] || fail "expected UNAVAILABLE, got ${st}"
pass "squeue outage is UNAVAILABLE"

# 2. Invalid job id means the job left the queue.
reset_mock
echo gone > "${MOCK_STATE}/squeue.mode"
st="$(_iht_squeue_job_status 111)"
[[ "${st}" == "GONE" ]] || fail "expected GONE, got ${st}"
pass "invalid job id is GONE"

# 3. Any RUNNING/PENDING task keeps the array active.
reset_mock
echo pending_running > "${MOCK_STATE}/squeue.mode"
st="$(_iht_squeue_job_status 111)"
[[ "${st}" == "ACTIVE" ]] || fail "expected ACTIVE, got ${st}"
pass "mixed pending/running is ACTIVE"

# 4. Wait must survive a controller blip and finish only after sacct COMPLETED.
reset_mock
echo down_then_running > "${MOCK_STATE}/squeue.mode"
echo completed > "${MOCK_STATE}/sacct.mode"
# After two failed queries, mock stays RUNNING. Flip to gone after a few calls.
(
  sleep 0.2
  echo gone > "${MOCK_STATE}/squeue.mode"
) &
_iht_wait_slurm_job 111 testjob >/dev/null
pass "wait survives squeue outage and completes"

# 5. sacct RUNNING after queue drain is not a terminal failure; wait continues.
reset_mock
echo gone > "${MOCK_STATE}/squeue.mode"
echo running > "${MOCK_STATE}/sacct.mode"
(
  sleep 0.2
  echo completed > "${MOCK_STATE}/sacct.mode"
) &
_iht_wait_slurm_job 222 testjob >/dev/null
pass "sacct RUNNING is retried until COMPLETED"

# 6. sacct FAILED is a real failure.
reset_mock
echo gone > "${MOCK_STATE}/squeue.mode"
echo failed > "${MOCK_STATE}/sacct.mode"
if _iht_wait_slurm_job 333 testjob >/dev/null; then
  fail "FAILED job was treated as success"
fi
pass "sacct FAILED fails the wait"

# 7. Persistent sacct outage must not succeed.
reset_mock
echo gone > "${MOCK_STATE}/squeue.mode"
echo down > "${MOCK_STATE}/sacct.mode"
if _iht_wait_slurm_job 444 testjob >/dev/null; then
  fail "sacct outage was treated as success"
fi
pass "sacct outage does not succeed"

# 8. sbatch retries controller errors and returns a numeric id.
reset_mock
echo fail_then_ok > "${MOCK_STATE}/sbatch.mode"
jid="$(_iht_sbatch_retry --parsable dummy.bash)"
[[ "${jid}" == "424242" ]] || fail "expected jid 424242, got ${jid}"
pass "sbatch retries then returns numeric id"

# 9. Non-numeric sbatch output is rejected.
reset_mock
echo bad_id > "${MOCK_STATE}/sbatch.mode"
if _iht_sbatch_retry dummy.bash >/dev/null; then
  fail "non-numeric job id accepted"
fi
pass "non-numeric sbatch id rejected"

# 10. Scratch gate fails closed if df cannot report Use%.
[[ -f "${GATE}" ]] || fail "missing scratch gate"
# shellcheck disable=SC1090
source "${GATE}"
scratch_use_pct() { echo ""; }
if scratch_use_gate >/dev/null; then
  fail "empty scratch Use% passed the gate"
fi
pass "scratch gate fails closed on empty Use%"

# 11. Skip helpers protect pruned/complete days on resume.
[[ -f "${SKIP}" ]] || fail "missing skip helper"
# shellcheck disable=SC1090
source "${SKIP}"
daydir="${WORKDIR}/era5_20170101"
mkdir -p "${daydir}/real" "${daydir}/metgrid" "${daydir}/ungrib"
if _iht_real_products_ok "${daydir}/real"; then
  fail "empty real dir counted as complete"
fi
touch "${daydir}/real/wrfinput_d01" "${daydir}/real/wrfbdy_d01" "${daydir}/real/wrflowinp_d01"
_iht_real_products_ok "${daydir}/real" || fail "complete real products not detected"
_iht_wps_day_done_or_real "${daydir}" real || fail "real-complete day should skip WPS"
pass "skip helpers detect complete real products"

romsdir="${WORKDIR}/f20170101/ocnG"
mkdir -p "${romsdir}"
if _iht_roms_products_ok "${romsdir}"; then
  fail "empty ocnG counted as complete"
fi
touch "${romsdir}/ocean_clm.nc" "${romsdir}/ocean_bry.nc"
_iht_roms_products_ok "${romsdir}" || fail "complete ocnG not detected"
pass "skip helpers detect complete ocnG products"

# 12. Campaign lock rejects a second orchestrator.
[[ -f "${CAMP}" ]] || fail "missing campaign guard"
# shellcheck disable=SC1090
source "${CAMP}"
lock="${WORKDIR}/campaign.lock"
_iht_campaign_lock "${lock}" || fail "first lock failed"
if bash -c "source '${CAMP}'; _iht_campaign_lock '${lock}'"; then
  fail "second lock succeeded"
fi
pass "campaign lock is exclusive"

echo "ALL_ROBUST_TESTS_PASSED"
