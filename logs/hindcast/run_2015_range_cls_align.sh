#!/bin/bash
# Parameterized 2015 CLS-aligned hindcast + pipelined parallel postprocess orchestrator.
# Environment parameters:
#   RUN_LABEL     - short label for logs (e.g. feb_mar_apr_2015, may_jun_2015)
#   PRIOR_DAY     - YYYYMMDD warm-start prior day (must have full triad)
#   RERUN_START   - YYYYMMDD first hindcast day to rerun
#   RERUN_END     - YYYYMMDD last hindcast day to rerun
#   REPOST_START  - optional YYYYMMDD first day for postprocess-only (e.g. 20150201)
#   REPOST_END    - optional YYYYMMDD last day for postprocess-only (e.g. 20150228)
# Invoked by run_2015_range_cls_align.sbatch; do not run on the login node.
# Writable: ft2 only. CLS /scratch/cawohdcst is read-only (never written).
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

RUN_LABEL="${RUN_LABEL:-range_2015}"
PRIOR_DAY="${PRIOR_DAY:?PRIOR_DAY required (YYYYMMDD)}"
RERUN_START="${RERUN_START:?RERUN_START required (YYYYMMDD)}"
RERUN_END="${RERUN_END:?RERUN_END required (YYYYMMDD)}"
REPOST_START="${REPOST_START:-}"
REPOST_END="${REPOST_END:-}"
# 1 = kick post and exit (daily chain). Next hindcast day can afterok this job
# while post still writes. Default 0 waits+verifies like the 2015 range jobs.
IHT_SKIP_FINAL_WAIT="${IHT_SKIP_FINAL_WAIT:-0}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_RANGE_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_RANGE_LOG:-${LOG_DIR}/${RUN_LABEL}_${STAMP}.log}"
mkdir -p "${LOG_DIR}"

banner() {
  echo
  echo "================================================================"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"
  echo "================================================================"
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

# shellcheck disable=SC1091
source "${WORK_BASE}/logs/hindcast/year_scratch_gate.bash"

df_gate() {
  local avail_t min_t from rem
  min_t="${MIN_SCRATCH_TIB:-40}"
  avail_t=$(df -B1 /scratch | awk 'NR==2 {printf "%d", $4/1024/1024/1024/1024}')
  if [[ "${RUN_LABEL:-}" == *2016* ]]; then
    from="${YEAR_GATE_FROM:-${RERUN_START}}"
    rem="$(year_days_inclusive "${from}" 20161231)"
    year_scratch_gate "${rem}" || return 1
    return 0
  fi
  echo "[df_gate] /scratch avail_TiB=${avail_t} min=${min_t}"
  [[ "${avail_t}" -ge "${min_t}" ]] || die "/scratch avail ${avail_t} TiB < ${min_t} TiB"
}

day_complete() {
  local day="$1"
  local rst="${FT2_OUT}/f${day}/cawo_g2.8.0_rst_${day}_12.nc"
  [[ -f "${rst}" ]] || return 1
  local sz
  sz=$(stat -c%s "${rst}")
  [[ "${sz}" -ge 10000000000 ]]
}

nc_has_pwave_bot() {
  local f="$1" hdr
  [[ -f "${f}" ]] || return 1
  hdr=$(ncdump -h "${f}" 2>/dev/null) || return 1
  [[ "${hdr}" == *"Pwave_bot"* ]]
}

his_fully_tm01() {
  local day="$1"
  local first last
  first=$(ls "${FT2_OUT}/f${day}"/cawo_g2.8.0_his_*_12_00002.nc 2>/dev/null | head -n 1 || true)
  last=$(ls "${FT2_OUT}/f${day}"/cawo_g2.8.0_his_*_12_00025.nc 2>/dev/null | head -n 1 || true)
  [[ -n "${first}" && -n "${last}" ]] || return 1
  nc_has_pwave_bot "${first}" || return 1
  nc_has_pwave_bot "${last}" || return 1
}

safe_install_binary() {
  local dest="$1"
  local src="${MODEL_BIN}"
  local want="${NEW_MD5}"
  local cur
  if [[ -f "${dest}" ]]; then
    cur=$(md5sum "${dest}" | awk '{print $1}')
    if [[ "${cur}" == "${want}" ]]; then
      echo "[binary] skip ${dest} (md5 already ${want})"
      return 0
    fi
  fi
  cp -f "${src}" "${dest}.new"
  mv -f "${dest}.new" "${dest}"
  cur=$(md5sum "${dest}" | awk '{print $1}')
  [[ "${cur}" == "${want}" ]] || die "binary md5 ${cur} != ${want} after install to ${dest}"
  echo "[binary] installed ${dest} md5=${cur}"
}

inject_nodelist() {
  local script="$1"
  [[ -f "${script}" ]] || die "missing ${script}"
  if grep -q 'nodelist=mdc\[372-557\]' "${script}"; then
    return 0
  fi
  python3 - "${script}" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
text = p.read_text()
line = "#SBATCH --nodelist=mdc[372-557]  # HPC racks 5-6 (iswr4+iswr5)\n"
for needle in ("#SBATCH --partition=HDCAST\n", "#SBATCH --nodes=1\n"):
    if needle in text:
        p.write_text(text.replace(needle, needle + line, 1))
        print("nodelist injected", p)
        raise SystemExit(0)
raise SystemExit(f"no anchor line in {p}")
PY
}

# mv into an existing backup dir fails with "Directory not empty" on retry
# (same IHT_RANGE_STAMP, dest already holds a previous archive).
archive_if_nonempty() {
  local src="$1" dest n=0
  [[ -d "${src}" ]] || return 0
  compgen -G "${src}/*" >/dev/null || return 0
  dest="${src}.pre_cls_align_${STAMP}"
  while [[ -e "${dest}" ]]; do
    n=$((n + 1))
    dest="${src}.pre_cls_align_${STAMP}.${n}"
  done
  echo "[backup] ${src} -> ${dest}"
  mv "${src}" "${dest}"
}

kick_postprocess() {
  local start="$1"
  local end="$2" rc
  local tag="${start}"
  [[ "${start}" == "${end}" ]] || tag="${start}_${end}"
  local plog="${LOG_DIR}/post_kick_${RUN_LABEL}_${tag}_${STAMP}.log"
  # Submit arrays in-process. Do not background: the orchestrator Slurm job
  # exiting would SIGKILL the kick before sbatch (empty post_kick log).
  banner "POSTPROCESS kick ${start}..${end} (--stage all --no-wait)"
  echo "post_kick_log=${plog}"
  set +e
  stdbuf -oL -eL bash "${WORK_BASE}/postprocess/run_postprocess.bash" \
    --start "${start}" --end "${end}" \
    --stage all \
    --no-wait \
    -v >>"${plog}" 2>&1
  rc=$?
  set -e
  echo "POST_KICK_RC=${rc} ${start}..${end}"
  [[ "${rc}" -eq 0 ]] || die "postprocess sbatch failed rc=${rc} log=${plog}"
}

day_post_complete() {
  local day="$1"
  local n
  n=$(ls "${FT2_POST}/ocean2d/f${day}"/*.nc 2>/dev/null | wc -l)
  [[ "${n}" -eq 24 ]] || return 1
  n=$(ls "${FT2_POST}/ocean3d/f${day}"/*.nc 2>/dev/null | wc -l)
  [[ "${n}" -eq 8 ]] || return 1
  n=$(ls "${FT2_POST}/wrf2d/f${day}"/*.nc 2>/dev/null | wc -l)
  [[ "${n}" -eq 8 ]] || return 1
  n=$(ls "${FT2_POST}/wrf3d/f${day}"/inacawo_hindcast_wrf3d_*.nc 2>/dev/null | wc -l)
  [[ "${n}" -eq 8 ]] || return 1
  return 0
}

wait_all_postprocess() {
  local day deadline now total_days
  local check_start="${REPOST_START:-${RERUN_START}}"
  local check_end="${RERUN_END}"
  banner "STAGE wait-post: drain kick PIDs + ${check_start}..${check_end} CLS-aligned outputs"
  if [[ "${#POST_KICK_PIDS[@]}" -gt 0 ]]; then
    echo "waiting for ${#POST_KICK_PIDS[@]} post_kick shell(s)"
    for pid in "${POST_KICK_PIDS[@]}"; do
      wait "${pid}" || echo "WARN: post_kick pid ${pid} exited non-zero (arrays may still run)"
    done
  fi
  total_days=0
  day="${check_start}"
  while [[ "${day}" -le "${check_end}" ]]; do
    total_days=$((total_days + 1))
    day=$(date -d "${day} +1 day" +%Y%m%d)
  done

  deadline=$(( $(date +%s) + 24*3600 ))
  while true; do
    local missing=0
    day="${check_start}"
    while [[ "${day}" -le "${check_end}" ]]; do
      if ! day_post_complete "${day}"; then
        missing=$((missing + 1))
      fi
      day=$(date -d "${day} +1 day" +%Y%m%d)
    done
    echo "[wait-post] incomplete_days=${missing}/${total_days} at $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    [[ "${missing}" -eq 0 ]] && break
    now=$(date +%s)
    [[ "${now}" -lt "${deadline}" ]] || die "postprocess wait timed out with ${missing} days incomplete"
    sleep 120
  done
  echo "STAGE_WAIT_POST_OK"
}

banner "${RUN_LABEL} CLS-aligned orchestrator start"
echo "log=${LOG}"
echo "host=$(hostname) job=${SLURM_JOB_ID:-none} partition=${SLURM_JOB_PARTITION:-none}"
echo "PRIOR_DAY=${PRIOR_DAY} RERUN=${RERUN_START}..${RERUN_END} REPOST=${REPOST_START:-none}..${REPOST_END:-none}"

cd "${WORK_BASE}"
set --
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

FT2_RUN="${CAWO_HINDCAST_RUN}"
FT2_OUT="${CAWO_OUTPUT}"
FT2_POST="${CAWO_POST}"
MODEL_BIN="${MODEL_BASE}/binaries/no_ramp_tides/coawstM"
NEW_MD5="e9a23c3f6b13aaf26c5fdec8e8ade2b1"
POST_KICK_PIDS=()
df_gate

[[ -f "${MODEL_BIN}" ]] || die "missing patched binary ${MODEL_BIN}"
bin_md5=$(md5sum "${MODEL_BIN}" | awk '{print $1}')
[[ "${bin_md5}" == "${NEW_MD5}" ]] || die "model binary md5 ${bin_md5} != ${NEW_MD5}"

# ---------------------------------------------------------------------------
# Stage 0a: pin postprocess scripts to mdc[372-557] (racks 5-6)
# ---------------------------------------------------------------------------
banner "STAGE pin-postprocess: ensure nodelist=mdc[372-557] on all 4 post scripts"
for pscript in \
  "${WORK_BASE}/postprocess/post_roms2d/slurm_run_post_roms2d.bash" \
  "${WORK_BASE}/postprocess/post_roms3d/slurm_run_post_roms3d.bash" \
  "${WORK_BASE}/postprocess/post_wrf2d/slurm_run_post_wrf2d.bash" \
  "${WORK_BASE}/postprocess/post_wrf3d/slurm_run_post_wrf3d.bash"; do
  inject_nodelist "${pscript}"
done
echo "STAGE_PIN_POST_OK"

# ---------------------------------------------------------------------------
# Stage 0b: verify prior triad
# ---------------------------------------------------------------------------
banner "STAGE triad: verify prior f${PRIOR_DAY}"
NEXT_DASH=$(date -d "${PRIOR_DAY} +1 day" +%Y-%m-%d)
NEXT_COMPACT=$(date -d "${PRIOR_DAY} +1 day" +%Y%m%d)
wrf_n=$(ls "${FT2_RUN}/f${PRIOR_DAY}/wrfrst_d01_${NEXT_DASH}_12:00:00_"* 2>/dev/null | wc -l)
swan_n=$(ls "${FT2_RUN}/f${PRIOR_DAY}/swan_rst.${NEXT_COMPACT}.120000.dat"* 2>/dev/null | wc -l)
roms_rst="${FT2_OUT}/f${PRIOR_DAY}/cawo_g2.8.0_rst_${PRIOR_DAY}_12.nc"
[[ "${wrf_n}" -eq 5952 ]] || die "wrfrst count ${wrf_n} != 5952 under f${PRIOR_DAY}"
[[ "${swan_n}" -eq 672 ]] || die "swan_rst count ${swan_n} != 672 under f${PRIOR_DAY}"
day_complete "${PRIOR_DAY}" || die "prior ${PRIOR_DAY} missing full ROMS rst (${roms_rst})"
echo "prior triad OK wrfrst=${wrf_n} swan=${swan_n} roms=${roms_rst}"
echo "STAGE_TRIAD_OK"

# ---------------------------------------------------------------------------
# Stage 0c: optional postprocess-only range (e.g. Feb 1-28 re-postprocess)
# ---------------------------------------------------------------------------
if [[ -n "${REPOST_START}" && -n "${REPOST_END}" ]]; then
  banner "STAGE repost-only: backup old post & kick CLS-aligned postprocess ${REPOST_START}..${REPOST_END}"
  day="${REPOST_START}"
  while [[ "${day}" -le "${REPOST_END}" ]]; do
    day_complete "${day}" || die "repost day ${day}: incomplete ROMS rst"
    his_fully_tm01 "${day}" || die "repost day ${day}: history missing full Pwave_bot"
    for prod in ocean2d ocean3d wrf2d wrf3d; do
      pdir="${FT2_POST}/${prod}/f${day}"
      archive_if_nonempty "${pdir}"
    done
    day=$(date -d "${day} +1 day" +%Y%m%d)
  done
  kick_postprocess "${REPOST_START}" "${REPOST_END}"
  echo "STAGE_REPOST_KICKED"
fi

# ---------------------------------------------------------------------------
# Stage 0d: busy-check on rerun days
# ---------------------------------------------------------------------------
banner "STAGE busy-check: no active HDCAST on ${RERUN_START}..${RERUN_END}"
busy=$(squeue -u "${USER}" -h -o '%A %j %Z' 2>/dev/null \
  | awk -v s="f${RERUN_START}" -v e="f${RERUN_END}" '{
      n=split($3, a, "/"); d=a[n];
      if (d >= s && d <= e && d ~ /^f[0-9]{8}$/) print
    }' || true)
if [[ -n "${busy}" ]]; then
  echo "${busy}"
  die "active jobs on rerun days — wait/scancel before starting"
fi
echo "BUSY_CHECK_OK"

# ---------------------------------------------------------------------------
# Stage 1: setup rerun range
# ---------------------------------------------------------------------------
banner "STAGE setup: run_hindcast ${RERUN_START}..${RERUN_END} --stage setup"
set +e
stdbuf -oL -eL bash "${WORK_BASE}/hindcast_run/run_hindcast.bash" \
  --start "${RERUN_START}" --end "${RERUN_END}" \
  --stage setup \
  -v
setup_rc=$?
set -e
if [[ "${setup_rc}" -ne 0 ]]; then
  echo "WARN: setup returned rc=${setup_rc}; continuing with safe binary repair + staged checks"
fi

banner "STAGE binary+nodelist: safe coawstM + nodelist for ${RERUN_START}..${RERUN_END}"
day="${RERUN_START}"
while [[ "${day}" -le "${RERUN_END}" ]]; do
  run="${FT2_RUN}/f${day}"
  [[ -d "${run}" ]] || die "missing run dir ${run}"
  safe_install_binary "${run}/coawstM"
  inject_nodelist "${run}/slurm_run_cawo_3way_hdcst.bash"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done

python3 - "${RERUN_START}" "${RERUN_END}" <<'PY'
import sys, os, hashlib
from datetime import datetime, timedelta
from pathlib import Path

root = Path(os.environ["CAWO_HINDCAST_RUN"])
out = Path(os.environ["CAWO_OUTPUT"])
new_md5 = "e9a23c3f6b13aaf26c5fdec8e8ade2b1"
day = datetime.strptime(sys.argv[1], "%Y%m%d")
end = datetime.strptime(sys.argv[2], "%Y%m%d")
checked = 0
while day <= end:
    tag = day.strftime("%Y%m%d")
    yest = (day - timedelta(days=1)).strftime("%Y%m%d")
    run = root / f"f{tag}"
    roms = (run / "roms.in").read_text()
    wrf = (run / "namelist.input").read_text()
    swan = (run / "swan.in").read_text()
    md5 = hashlib.md5((run / "coawstM").read_bytes()).hexdigest()
    ini = f"ININAME == {out}/f{yest}/cawo_g2.8.0_rst_{yest}_12.nc"
    hot = f"INITIAL HOTSTART MULTIPLE '../f{yest}/swan_rst.{tag}.120000.dat'"
    rst = f"RST_INNAME                          = '../f{yest}/wrfrst_d<domain>_<date>',"
    checks = {
        "binary_md5": md5 == new_md5,
        "Hout(idWpbt)==T": "Hout(idWpbt) == T" in roms,
        "reset_simulation_start": "reset_simulation_start" in wrf,
        "NRREC==-1": "NRREC == -1" in roms,
        "ININAME": ini in roms,
        "RST_INNAME": rst in wrf,
        "HOTSTART": hot in swan,
        "nodelist": "nodelist=mdc[372-557]" in (run / "slurm_run_cawo_3way_hdcst.bash").read_text(),
    }
    bad = [name for name, ok in checks.items() if not ok]
    if bad:
        print(tag, "FAIL", ",".join(bad))
        raise SystemExit(1)
    checked += 1
    day += timedelta(days=1)
print(f"STAGED_OK ({checked} days)")
PY
echo "STAGE_SETUP_OK"
df_gate

# ---------------------------------------------------------------------------
# Stage 1b: backup pre-existing raw & post outputs for rerun range
# ---------------------------------------------------------------------------
banner "STAGE backup-outputs: archive pre-existing raw & post for ${RERUN_START}..${RERUN_END}"
day="${RERUN_START}"
while [[ "${day}" -le "${RERUN_END}" ]]; do
  out_dir="${FT2_OUT}/f${day}"
  archive_if_nonempty "${out_dir}"
  mkdir -p "${out_dir}"

  for prod in ocean2d ocean3d wrf2d wrf3d; do
    archive_if_nonempty "${FT2_POST}/${prod}/f${day}"
  done
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "BACKUP_OUTPUTS_OK"

# ---------------------------------------------------------------------------
# Stage 2: submit HDCAST one day at a time; kick postprocess as each finishes
# ---------------------------------------------------------------------------
banner "STAGE submit+post pipeline: ${RERUN_START}..${RERUN_END}"
day="${RERUN_START}"
while [[ "${day}" -le "${RERUN_END}" ]]; do
  banner "HINDCAST day ${day}"
  stdbuf -oL -eL bash "${WORK_BASE}/hindcast_run/run_hindcast.bash" \
    --start "${day}" --end "${day}" \
    --stage submit \
    -v
  day_complete "${day}" || die "day ${day} incomplete after submit (no full ROMS rst)"
  his_fully_tm01 "${day}" || die "day ${day} history not fully TM01 after submit"
  echo "complete_tm01 ${day}"
  kick_postprocess "${day}" "${day}"
  YEAR_GATE_FROM="${day}" df_gate
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "STAGE_SUBMIT_OK"

if [[ "${IHT_SKIP_FINAL_WAIT}" == "1" ]]; then
  echo "STAGE_POSTPROCESS_KICKED (IHT_SKIP_FINAL_WAIT=1; not waiting for post)"
  echo "${RUN_LABEL^^}_DAY_${RERUN_START}_SUBMIT_OK"
  banner "${RUN_LABEL} day ${RERUN_START} submit+post-kick finished"
  exit 0
fi

# ---------------------------------------------------------------------------
# Stage 3: wait for all kicked postprocess arrays to finish writing products
# ---------------------------------------------------------------------------
wait_all_postprocess
echo "STAGE_POSTPROCESS_OK"

# ---------------------------------------------------------------------------
# Stage 4: verification
# ---------------------------------------------------------------------------
VERIFY_START="${REPOST_START:-${RERUN_START}}"
banner "STAGE verify: TM01 + CLS-aligned postprocess for ${VERIFY_START}..${RERUN_END}"
python3 - "${VERIFY_START}" "${RERUN_END}" <<'PY'
import sys, os
from datetime import datetime, timedelta
from pathlib import Path

out = Path(os.environ["CAWO_OUTPUT"])
post = Path(os.environ["CAWO_POST"])
day = datetime.strptime(sys.argv[1], "%Y%m%d")
end = datetime.strptime(sys.argv[2], "%Y%m%d")
totals = {"ocean2d": 0, "ocean3d": 0, "wrf2d": 0, "wrf3d": 0}
expected = {"ocean2d": 24, "ocean3d": 8, "wrf2d": 8, "wrf3d": 8}
days_ok = 0

while day <= end:
    tag = day.strftime("%Y%m%d")
    his = sorted((out / f"f{tag}").glob("cawo_g2.8.0_his_*_12_*.nc"))
    if len(his) < 24:
        raise SystemExit(f"{tag}: only {len(his)} history files")
    for prod, exp in expected.items():
        pat = "inacawo_hindcast_wrf3d_*.nc" if prod == "wrf3d" else "*.nc"
        files = sorted((post / prod / f"f{tag}").glob(pat))
        totals[prod] += len(files)
        if len(files) != exp:
            raise SystemExit(f"{tag}: {prod} count {len(files)} != {exp}")
    days_ok += 1
    day += timedelta(days=1)

print(f"DAYS_OK={days_ok} TOTALS={totals}")
PY

for tag in "${VERIFY_START}" "${RERUN_START}" "${RERUN_END}"; do
  o2d=$(ls "${FT2_POST}/ocean2d/f${tag}"/*.nc | head -n 1)
  o2d_hdr=$(ncdump -h "${o2d}" 2>/dev/null) || die "ncdump failed on ${o2d}"
  [[ "${o2d_hdr}" == *"sea_surface_wave_mean_period"* ]] || die "sea_surface_wave_mean_period missing in ${o2d}"
  [[ "${o2d_hdr}" != *"wind_sea_wlen"* ]] || die "unexpected wind_sea_wlen in ${o2d}"
  [[ "${o2d_hdr}" != *"prim_swell_wlen"* ]] || die "unexpected prim_swell_wlen in ${o2d}"

  w2d=$(ls "${FT2_POST}/wrf2d/f${tag}"/*.nc | head -n 1)
  w2d_hdr=$(ncdump -h "${w2d}" 2>/dev/null) || die "ncdump failed on ${w2d}"
  [[ "${w2d_hdr}" == *"ACCUM_PCP_TOT"* ]] || die "ACCUM_PCP_TOT missing in ${w2d}"
  [[ "${w2d_hdr}" == *'ACCUM_PCP_TOT:units = "mm"'* ]] || die "ACCUM_PCP_TOT units != mm in ${w2d}"
  echo "SCHEMA_OK ${tag}"
done

echo "STAGE_VERIFY_OK"
echo "${RUN_LABEL^^}_CLS_ALIGN_OK"
banner "${RUN_LABEL} CLS-aligned orchestrator finished"
