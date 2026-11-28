#!/bin/bash
# Mar–Jun 2015 continuation orchestrator (20150301–20150630 → one log).
# Invoked by run_mar_jun2015_chain.sbatch; do not run on the login node.
# Writable: ft2 only. CLS /scratch/cawohdcst is read-only (copy from only).
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_MARJUN2015_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_MARJUN2015_LOG:-${LOG_DIR}/mar_jun2015_chain_${STAMP}.log}"
mkdir -p "${LOG_DIR}"

if [[ -n "${SLURM_JOB_ID:-}" ]]; then
  stdbuf -oL -eL true >/dev/null 2>&1 || true
fi

# --- timing helpers (UTC timestamps + human durations in main log) ---
ts_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
now_epoch() { date -u +%s; }

fmt_dur() {
  local sec="${1:-0}" h m s
  if [[ "${sec}" -lt 0 ]]; then sec=0; fi
  h=$((sec / 3600))
  m=$(((sec % 3600) / 60))
  s=$((sec % 60))
  printf '%dh%02dm%02ds' "${h}" "${m}" "${s}"
}

logts() {
  echo "[$(ts_utc)] $*"
}

# Persist chain start across resume jobs so total_elapsed stays continuous.
TIMING_STATE="${LOG_DIR}/mar_jun2015_chain_timing.env"
if [[ -f "${TIMING_STATE}" ]]; then
  # shellcheck disable=SC1090
  source "${TIMING_STATE}"
fi
if [[ -z "${CHAIN_T0:-}" ]]; then
  CHAIN_T0="$(now_epoch)"
  echo "CHAIN_T0=${CHAIN_T0}" >"${TIMING_STATE}"
fi

total_elapsed() {
  fmt_dur "$(($(now_epoch) - CHAIN_T0))"
}

banner() {
  echo
  echo "================================================================"
  echo "[$(ts_utc)] $*  (total_elapsed=$(total_elapsed))"
  echo "================================================================"
}

die() {
  echo "ERROR: [$(ts_utc)] $*" >&2
  exit 1
}

# Scratch free space in TiB (integer). Abort if below MIN_SCRATCH_TIB.
df_gate() {
  local avail_t min_t label
  label="${1:-df_gate}"
  min_t="${MIN_SCRATCH_TIB:-40}"
  avail_t=$(df -B1 /scratch | awk 'NR==2 {printf "%d", $4/1024/1024/1024/1024}')
  echo "[${label}] /scratch avail_TiB=${avail_t} min=${min_t}"
  if [[ "${avail_t}" -lt "${min_t}" ]]; then
    die "${label}: /scratch avail ${avail_t} TiB < ${min_t} TiB — abort"
  fi
}

assert_ft2_path() {
  local p="$1"
  case "${p}" in
    /scratch/cawohdcst_ft2/*|/home/cawohdcst_ft2/*) ;;
    *) die "refusing non-ft2 path: ${p}" ;;
  esac
}

day_complete() {
  # True if ft2 output day has a full-size ROMS rst (~14G).
  local day="$1"
  local rst="${FT2_OUT}/f${day}/cawo_g2.8.0_rst_${day}_12.nc"
  [[ -f "${rst}" ]] || return 1
  local sz
  sz=$(stat -c%s "${rst}")
  [[ "${sz}" -ge 10000000000 ]]
}

banner "Mar–Jun 2015 continuation driver start (cap 20150630)"
echo "log=${LOG}"
echo "host=$(hostname) job=${SLURM_JOB_ID:-none} partition=${SLURM_JOB_PARTITION:-none}"
logts "CHAIN_T0_epoch=${CHAIN_T0} timing_state=${TIMING_STATE}"

cd "${WORK_BASE}"
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

CLS=/scratch/cawohdcst/data
FT2_IN="${CAWO_INPUT}"
FT2_RUN="${CAWO_HINDCAST_RUN}"
FT2_OUT="${CAWO_OUTPUT}"
PRIOR=20150228
START=20150301
END=20150630
FORCE_START=20150302
FORCE_END=20150701
assert_ft2_path "${FT2_IN}"
assert_ft2_path "${FT2_RUN}"
assert_ft2_path "${FT2_OUT}"
df_gate "start"

# ---------------------------------------------------------------------------
# Stage 0: verify ft2 prior triad (no CLS writes)
# ---------------------------------------------------------------------------
banner "STAGE triad: verify ft2 f${PRIOR}"
_stage_t0="$(now_epoch)"
FT2_PRIOR="${FT2_RUN}/f${PRIOR}"
WRF_TAG="wrfrst_d01_2015-03-01_12:00:00"
wrf_n=$(ls "${FT2_PRIOR}/${WRF_TAG}_"* 2>/dev/null | wc -l)
swan_n=$(ls "${FT2_PRIOR}/swan_rst.20150301.120000.dat"* 2>/dev/null | wc -l)
roms_rst="${FT2_OUT}/f${PRIOR}/cawo_g2.8.0_rst_${PRIOR}_12.nc"
[[ "${wrf_n}" -eq 5952 ]] || die "wrfrst count ${wrf_n} != 5952 under ${FT2_PRIOR}"
[[ "${swan_n}" -eq 672 ]] || die "swan_rst count ${swan_n} != 672 under ${FT2_PRIOR}"
[[ -f "${roms_rst}" ]] || die "missing ROMS rst ${roms_rst}"
if find "${FT2_PRIOR}" -maxdepth 1 -type l -name "${WRF_TAG}_*" 2>/dev/null | grep -q .; then
  die "symlink wrfrst under ${FT2_PRIOR}"
fi
echo "triad OK wrfrst=${wrf_n} swan=${swan_n} roms=${roms_rst}"
logts "STAGE_TRIAD_OK runtime=$(fmt_dur "$(($(now_epoch) - _stage_t0))") total_elapsed=$(total_elapsed)"
echo "STAGE_TRIAD_OK"

# ---------------------------------------------------------------------------
# Stage 1: copy CLS forcing → ft2 (resume-safe)
# ---------------------------------------------------------------------------
banner "STAGE forcing: CLS → ft2 for ${FORCE_START}..${FORCE_END}"
_stage_t0="$(now_epoch)"
copy_tree() {
  local src="$1" dest="$2"
  mkdir -p "${dest}"
  cp -aL "${src}/." "${dest}/"
}

day=${FORCE_START}
while [[ "${day}" -le ${FORCE_END} ]]; do
  dest_clm="${FT2_IN}/roms_forcing/f${day}/ocnG/ocean_clm.nc"
  dest_bry="${FT2_IN}/roms_forcing/f${day}/ocnG/ocean_bry.nc"
  src_clm="${CLS}/roms_forcing/f${day}/ocnG/ocean_clm.nc"
  src_bry="${CLS}/roms_forcing/f${day}/ocnG/ocean_bry.nc"
  if [[ -f "${dest_clm}" && -f "${dest_bry}" ]] \
    && [[ "$(stat -c%s "${dest_clm}")" -eq "$(stat -c%s "${src_clm}")" ]] \
    && [[ "$(stat -c%s "${dest_bry}")" -eq "$(stat -c%s "${src_bry}")" ]] \
    && [[ -d "${FT2_IN}/era5/era5_${day}" ]] \
    && [[ -d "${FT2_IN}/swan_bcs/era5_${day}" ]]; then
    echo "forcing skip ${day}"
  else
    echo "forcing ${day}"
    [[ -d "${CLS}/era5/era5_${day}" ]] || die "CLS era5 missing ${day}"
    [[ -d "${CLS}/swan_bcs/era5_${day}" ]] || die "CLS swan_bcs missing ${day}"
    [[ -f "${src_clm}" ]] || die "CLS ocean_clm missing ${day}"
    [[ -f "${src_bry}" ]] || die "CLS ocean_bry missing ${day}"
    copy_tree "${CLS}/era5/era5_${day}" "${FT2_IN}/era5/era5_${day}"
    copy_tree "${CLS}/swan_bcs/era5_${day}" "${FT2_IN}/swan_bcs/era5_${day}"
    mkdir -p "${FT2_IN}/roms_forcing/f${day}/ocnG"
    cp -aL "${src_clm}" "${src_bry}" "${FT2_IN}/roms_forcing/f${day}/ocnG/"
  fi
  day=$(date -d "${day} +1 day" +%Y%m%d)
done

sample=20150415
if find "${FT2_IN}/era5/era5_${sample}" "${FT2_IN}/swan_bcs/era5_${sample}" \
  "${FT2_IN}/roms_forcing/f${sample}" -type l 2>/dev/null | grep -q .; then
  die "symlink found in staged forcing (sample ${sample})"
fi
logts "STAGE_FORCING_OK runtime=$(fmt_dur "$(($(now_epoch) - _stage_t0))") total_elapsed=$(total_elapsed)"
echo "STAGE_FORCING_OK"
df_gate "after_forcing"

# ---------------------------------------------------------------------------
# Stage 2: WPS on DEV1 + prune metgrid/ungrib (ft2 only)
# ---------------------------------------------------------------------------
banner "STAGE wps: ungrib,metgrid,real ${START}..${END} on DEV1"
_stage_t0="$(now_epoch)"
need_wps=0
day=${START}
while [[ "${day}" -le ${END} ]]; do
  real_dir="${WPS_RUN_DIR}/era5_${day}/real"
  if [[ -f "${real_dir}/wrfinput_d01" && -f "${real_dir}/wrfbdy_d01" && -f "${real_dir}/wrflowinp_d01" ]]; then
    :
  else
    need_wps=1
    break
  fi
  day=$(date -d "${day} +1 day" +%Y%m%d)
done

if [[ "${need_wps}" -eq 1 ]]; then
  stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
    --start "${START}" --end "${END}" \
    --stage wps \
    --partition DEV1 \
    --wait \
    -v
else
  echo "wps products already present for ${START}..${END} — skip preprocess"
fi

day=${START}
while [[ "${day}" -le ${END} ]]; do
  real_dir="${WPS_RUN_DIR}/era5_${day}/real"
  assert_ft2_path "${WPS_RUN_DIR}/era5_${day}"
  for name in wrfinput_d01 wrfbdy_d01 wrflowinp_d01; do
    [[ -f "${real_dir}/${name}" ]] || die "missing ${real_dir}/${name}"
    [[ ! -L "${real_dir}/${name}" ]] || die "symlink ${real_dir}/${name}"
  done
  # Prune intermediates (ft2 only)
  for sub in metgrid ungrib; do
    if [[ -d "${WPS_RUN_DIR}/era5_${day}/${sub}" ]]; then
      rm -rf "${WPS_RUN_DIR}/era5_${day}/${sub}"
      echo "pruned wps ${day}/${sub}"
    fi
  done
  echo "wps real OK ${day}"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
logts "STAGE_WPS_OK runtime=$(fmt_dur "$(($(now_epoch) - _stage_t0))") total_elapsed=$(total_elapsed)"
echo "STAGE_WPS_OK"
df_gate "after_wps"

# ---------------------------------------------------------------------------
# Stage 3: hindcast setup + nodelist inject + namelist check
# ---------------------------------------------------------------------------
banner "STAGE setup: run_hindcast ${START}..${END} --stage setup"
_stage_t0="$(now_epoch)"
# Resume-safe: only ensure incomplete days have namelists/slurm (pruned completed
# days may lack roms.in). Never rewrite a day that is currently mid-run if scripts exist.
setup_from=""
_d=${START}
while [[ "${_d}" -le ${END} ]]; do
  if ! day_complete "${_d}"; then
    if [[ -z "${setup_from}" ]]; then
      setup_from="${_d}"
    fi
  fi
  _d=$(date -d "${_d} +1 day" +%Y%m%d)
done
if [[ -z "${setup_from}" ]]; then
  logts "setup skip — all days ${START}..${END} already complete"
elif [[ -f "${FT2_RUN}/f${setup_from}/roms.in" && -f "${FT2_RUN}/f${setup_from}/slurm_run_cawo_3way_hdcst.bash" ]] \
  && [[ -f "${FT2_RUN}/f${END}/roms.in" && -f "${FT2_RUN}/f${END}/slurm_run_cawo_3way_hdcst.bash" ]]; then
  logts "setup skip — incomplete range ${setup_from}..${END} already has namelists/slurm"
else
  logts "setup run ${setup_from}..${END}"
  stdbuf -oL -eL bash "${WORK_BASE}/hindcast_run/run_hindcast.bash" \
    --start "${setup_from}" --end "${END}" \
    --stage setup \
    -v
fi

# Only touch incomplete days (completed/pruned dirs may be empty placeholders).
CHECK_FROM="${setup_from:-${START}}"
export CHECK_FROM

banner "STAGE nodelist: inject mdc[372-557] into ft2 day slurm scripts (${CHECK_FROM}..${END})"
python3 - <<'PY'
from pathlib import Path
import os
from datetime import datetime, timedelta

root = Path(os.environ["CAWO_HINDCAST_RUN"])
line = "#SBATCH --nodelist=mdc[372-557]  # HPC racks 5-6 (iswr4+iswr5)\n"
day = datetime.strptime(os.environ["CHECK_FROM"], "%Y%m%d")
end = datetime(2015, 6, 30)
while day <= end:
    tag = day.strftime("%Y%m%d")
    script = root / f"f{tag}" / "slurm_run_cawo_3way_hdcst.bash"
    if not script.is_file():
        raise SystemExit(f"missing {script}")
    text = script.read_text()
    if "nodelist=mdc[372-557]" in text:
        print("nodelist ok", tag)
    else:
        needle = "#SBATCH --partition=HDCAST\n"
        if needle not in text:
            raise SystemExit(f"partition line missing in {script}")
        script.write_text(text.replace(needle, needle + line, 1))
        if "nodelist=mdc[372-557]" not in script.read_text():
            raise SystemExit(f"nodelist inject failed {tag}")
        print("nodelist injected", tag)
    day += timedelta(days=1)
print("NODELIST_OK")
PY

python3 - <<'PY'
from datetime import datetime, timedelta
from pathlib import Path
import os

root = Path(os.environ["CAWO_HINDCAST_RUN"])
out = Path(os.environ["CAWO_OUTPUT"])
day = datetime.strptime(os.environ["CHECK_FROM"], "%Y%m%d")
end = datetime(2015, 6, 30)
while day <= end:
    tag = day.strftime("%Y%m%d")
    yest = (day - timedelta(days=1)).strftime("%Y%m%d")
    roms = (root / f"f{tag}" / "roms.in").read_text()
    wrf = (root / f"f{tag}" / "namelist.input").read_text()
    swan = (root / f"f{tag}" / "swan.in").read_text()
    ini = f"ININAME == {out}/f{yest}/cawo_g2.8.0_rst_{yest}_12.nc"
    hot = f"INITIAL HOTSTART MULTIPLE '../f{yest}/swan_rst.{tag}.120000.dat'"
    rst = "RST_INNAME                          = '../f{yest}/wrfrst_d<domain>_<date>',".format(yest=yest)
    checks = {
        "NRREC==-1": "NRREC == -1" in roms,
        "no cold ININAME": "ocean_ini.nc" not in roms.split("ININAME ==")[1].splitlines()[0],
        "ININAME": ini in roms,
        "restart": "restart                             = .true.," in wrf,
        "RST_INNAME": rst in wrf,
        "HOTSTART": hot in swan,
    }
    bad = [name for name, ok in checks.items() if not ok]
    print(tag, "OK" if not bad else "FAIL " + ",".join(bad))
    if bad:
        raise SystemExit(1)
    day += timedelta(days=1)
print("NAMELIST_OK")
PY
logts "STAGE_SETUP_OK runtime=$(fmt_dur "$(($(now_epoch) - _stage_t0))") total_elapsed=$(total_elapsed)"
echo "STAGE_SETUP_OK"
df_gate "after_setup"

# ---------------------------------------------------------------------------
# Stage 4: submit HDCAST day-by-day (skip complete; prune run dirs)
# ---------------------------------------------------------------------------
banner "STAGE submit: HDCAST ${START}..${END} (skip complete, prune run>2d)"
_submit_t0="$(now_epoch)"
_days_run=0
_days_skip=0

# Resolve partition like submit_days
if [[ -z "${IHT_SLURM_PARTITION:-}" ]]; then
  # shellcheck source=/dev/null
  source "${WORK_BASE}/src/slurm_partition.bash"
  PARTITION_ARG=""
  _iht_resolve_slurm_partition
fi
logts "[submit] partition=${IHT_SLURM_PARTITION}"

day=${START}
while [[ "${day}" -le ${END} ]]; do
  df_gate "before_${day}"

  if day_complete "${day}"; then
    _days_skip=$((_days_skip + 1))
    logts "day=${day} SKIP complete  total_elapsed=$(total_elapsed)"
  else
    run_dir="${FT2_RUN}/f${day}"
    out_dir="${FT2_OUT}/f${day}"
    assert_ft2_path "${run_dir}"
    mkdir -p "${out_dir}"
    cd "${run_dir}"
    [[ -f slurm_run_cawo_3way_hdcst.bash ]] || die "missing slurm script in ${run_dir}"
    grep -q 'nodelist=mdc\[372-557\]' slurm_run_cawo_3way_hdcst.bash \
      || die "nodelist missing in ${run_dir}/slurm_run_cawo_3way_hdcst.bash"

    _day_t0="$(now_epoch)"
    logts "day=${day} START submit"
    # If an HDCAST job is already running this day (e.g. after orchestrator bounce), adopt it.
    jobid=$(squeue -u "${USER}" -h -o '%A %Z' 2>/dev/null \
      | awk -v d="${run_dir}" '$2 == d {print $1; exit}')
    if [[ -n "${jobid}" ]]; then
      logts "day=${day} ADOPT existing job ${jobid}"
    else
      jobid=$(sbatch --partition="${IHT_SLURM_PARTITION}" slurm_run_cawo_3way_hdcst.bash | awk '{print $4}')
      logts "day=${day} Job submitted: ${jobid}"
    fi
    log_file="${run_dir}/log_run_${jobid}.out"
    echo "[submit] slurm log → ${log_file}"

    status=0
    while [[ ${status} -eq 0 ]]; do
      sleep 10
      if [[ -f "${log_file}" ]]; then
        status=$(grep -c "ROMS/TOMS: DONE" "${log_file}" 2>/dev/null || true)
      fi
      if ! squeue -j "${jobid}" -h 2>/dev/null | grep -q .; then
        if [[ -f "${log_file}" ]]; then
          status=$(grep -c "ROMS/TOMS: DONE" "${log_file}" 2>/dev/null || true)
        fi
        if [[ ${status} -eq 0 ]]; then
          echo "ERROR: job ${jobid} left queue without ROMS/TOMS: DONE" >&2
          [[ -f "${log_file}" ]] && tail -40 "${log_file}" >&2 || true
          exit 1
        fi
        break
      fi
    done

    if squeue -j "${jobid}" -h 2>/dev/null | grep -q .; then
      logts "day=${day} DONE detected — scancel job ${jobid}"
      scancel "${jobid}" 2>/dev/null || true
    else
      logts "day=${day} DONE detected; job ${jobid} already left queue"
    fi
    while squeue -j "${jobid}" -h 2>/dev/null | grep -q .; do
      sleep 5
    done
    day_complete "${day}" || die "day ${day} missing full ROMS rst after DONE"
    _day_rt=$(($(now_epoch) - _day_t0))
    _days_run=$((_days_run + 1))
    logts "day=${day} FINISHED job=${jobid} day_runtime=$(fmt_dur "${_day_rt}") total_elapsed=$(total_elapsed) days_run=${_days_run} days_skip=${_days_skip}"
  fi

  # Prune run dirs older than 2 days (ft2 only); keep PRIOR and last two calendar days
  prune_day=$(date -d "${day} -2 day" +%Y%m%d)
  if [[ "${prune_day}" -ge ${START} && "${prune_day}" -lt ${day} ]]; then
    prune_dir="${FT2_RUN}/f${prune_day}"
    # Keep wrfrst/swan needed by next day: prune_day+1 needs prune_day restarts.
    # Only prune when day >= prune_day+2, i.e. prune_day = day-2 is still needed by day-1.
    # Safe prune target: day-3 (two completed successors exist).
    safe_prune=$(date -d "${day} -3 day" +%Y%m%d)
    if [[ "${safe_prune}" -ge ${START} ]]; then
      safe_dir="${FT2_RUN}/f${safe_prune}"
      assert_ft2_path "${safe_dir}"
      if [[ -d "${safe_dir}" ]]; then
        # Remove bulky wrfout; keep wrfrst/swan/namelists for audit unless very old
        rm -f "${safe_dir}"/wrfout_d01_* 2>/dev/null || true
        # Full remove of run dir content older than keep-2 policy once day-1 and day exist
        keep1=$(date -d "${day} -1 day" +%Y%m%d)
        if day_complete "${keep1}" && day_complete "${day}"; then
          echo "pruning run dir ${safe_prune}"
          rm -rf "${safe_dir}"
          mkdir -p "${safe_dir}"  # placeholder so path stays predictable
          echo "pruned ${safe_dir}"
        fi
      fi
    fi
  fi

  day=$(date -d "${day} +1 day" +%Y%m%d)
done
cd "${WORK_BASE}"
logts "STAGE_SUBMIT_OK submit_runtime=$(fmt_dur "$(($(now_epoch) - _submit_t0))") days_run=${_days_run} days_skip=${_days_skip} total_elapsed=$(total_elapsed)"
echo "STAGE_SUBMIT_OK"

# ---------------------------------------------------------------------------
# Stage 5: findings (reported only)
# ---------------------------------------------------------------------------
banner "STAGE findings: update warm-start report"
python3 - <<'PY'
from pathlib import Path

path = Path.home() / "inacawo-hindcast-progress/docs/reports/cls_baseline_warm_start_findings.md"
text = path.read_text()
marker = "MAR_JUN2015_CHAIN_NOTE"
note = (
    " On 2026-11-27 ft2 submitted a warm-start continuation **20150301–20150630** "
    "from the ft2 `20150228` triad (CLS forcing copy; no Mercator). Unified log: "
    "`$WORK_BASE/logs/hindcast/mar_jun2015_chain_*.log`. Cap is 30 Jun 2015. "
    "Claim level reported only. "
    f"<!-- {marker} -->"
)
prose = note.split("<!--")[0]
for token in ("/home/", "/scratch/", "period_2015"):
    if token in prose:
        raise SystemExit(f"introduced forbidden token {token}")

if marker in text:
    print("findings already contain Mar–Jun note")
else:
    needle = "No CLS February history exists for identity comparison."
    if needle not in text:
        raise SystemExit("status needle missing in findings report")
    text = text.replace(needle, needle + note, 1)
    feb_row = (
        "| Done (reported) | ft2 warm start `20150201`–`20150228` from CLS `20150131`; "
        "see unified hindcast log |"
    )
    mar_row = (
        "| Done (reported) | ft2 warm start `20150301`–`20150630` from ft2 `20150228`; "
        "see unified hindcast log |"
    )
    if "20150301`–`20150630`" not in text:
        if feb_row not in text:
            raise SystemExit("February Done row missing")
        text = text.replace(feb_row, feb_row + "\n" + mar_row, 1)
    path.write_text(text)
    print("updated", path)
print("FINDINGS_OK")
PY

echo "MAR_JUN2015_CHAIN_OK"
logts "MAR_JUN2015_CHAIN_OK total_elapsed=$(total_elapsed) days_run=${_days_run:-0} days_skip=${_days_skip:-0}"
banner "Mar–Jun 2015 continuation driver finished"
