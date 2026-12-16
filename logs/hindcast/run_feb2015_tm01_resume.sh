#!/bin/bash
# February 2015 TM01 resume orchestrator (selective, pipelined postprocess).
# - 20150201-23: raw already TM01-fixed (CLS-origin warm-start) → postprocess ASAP
# - 20150224-28: rerun from f20150223; after each day raw is ready, kick postprocess
#   for that day (--no-wait) while the next hindcast day starts
# - Postprocess --stage all (roms2d/3d + wrf2d/3d); wait for outputs before verify
# Invoked by run_feb2015_tm01_resume.sbatch; do not run on the login node.
# Writable: ft2 only. CLS /scratch/cawohdcst is read-only (never written).
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_FEB2015_TM01_RESUME_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_FEB2015_TM01_RESUME_LOG:-${LOG_DIR}/feb2015_tm01_resume_${STAMP}.log}"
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

df_gate() {
  local avail_t min_t
  min_t="${MIN_SCRATCH_TIB:-40}"
  avail_t=$(df -B1 /scratch | awk 'NR==2 {printf "%d", $4/1024/1024/1024/1024}')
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
  # Avoid pipefail+grep -q SIGPIPE false negatives: capture header then match.
  local f="$1" hdr
  [[ -f "${f}" ]] || return 1
  hdr=$(ncdump -h "${f}" 2>/dev/null) || return 1
  [[ "${hdr}" == *"Pwave_bot"* ]]
}

his_fully_tm01() {
  # First and last history records must both carry Pwave_bot (rejects hybrid days).
  local day="$1"
  local first last
  first=$(ls "${FT2_OUT}/f${day}"/cawo_g2.8.0_his_*_12_00002.nc 2>/dev/null | head -n 1 || true)
  last=$(ls "${FT2_OUT}/f${day}"/cawo_g2.8.0_his_*_12_00025.nc 2>/dev/null | head -n 1 || true)
  [[ -n "${first}" && -n "${last}" ]] || return 1
  nc_has_pwave_bot "${first}" || return 1
  nc_has_pwave_bot "${last}" || return 1
}

safe_install_binary() {
  # Avoid "Text file busy": skip if md5 matches; else write .new then mv -f.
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

# Kick postprocess for a date range without blocking the hindcast chain.
# --no-wait submits all selected product arrays immediately (concurrent stages).
kick_postprocess() {
  local start="$1"
  local end="$2"
  local tag="${start}"
  [[ "${start}" == "${end}" ]] || tag="${start}_${end}"
  local plog="${LOG_DIR}/post_kick_${tag}_${STAMP}.log"
  banner "POSTPROCESS kick ${start}..${end} (--no-wait, detached)"
  echo "post_kick_log=${plog}"
  (
    set +e
    stdbuf -oL -eL bash "${WORK_BASE}/postprocess/run_postprocess.bash" \
      --start "${start}" --end "${end}" \
      --stage all \
      --no-wait \
      -v
    echo "POST_KICK_RC=$? ${start}..${end}" 
  ) >>"${plog}" 2>&1 &
  POST_KICK_PIDS+=("$!")
  echo "POST_KICK_PID=$! range=${start}..${end}"
}

day_post_complete() {
  local day="$1"
  local n
  n=$(ls "${FT2_POST}/ocean2d/f${day}"/*.nc 2>/dev/null | wc -l)
  [[ "${n}" -eq 8 ]] || return 1
  n=$(ls "${FT2_POST}/ocean3d/f${day}"/*.nc 2>/dev/null | wc -l)
  [[ "${n}" -ge 1 ]] || return 1
  n=$(ls "${FT2_POST}/wrf2d/f${day}"/*.nc 2>/dev/null | wc -l)
  [[ "${n}" -ge 1 ]] || return 1
  n=$(ls "${FT2_POST}/wrf3d/f${day}"/*.nc 2>/dev/null | wc -l)
  [[ "${n}" -ge 1 ]] || return 1
  return 0
}

wait_all_postprocess() {
  local day deadline now
  banner "STAGE wait-post: drain kick PIDs + Feb ocean2d/3d wrf2d/3d outputs"
  if [[ "${#POST_KICK_PIDS[@]}" -gt 0 ]]; then
    echo "waiting for ${#POST_KICK_PIDS[@]} post_kick shell(s): ${POST_KICK_PIDS[*]}"
    for pid in "${POST_KICK_PIDS[@]}"; do
      wait "${pid}" || echo "WARN: post_kick pid ${pid} exited non-zero (arrays may still run)"
    done
  fi
  # Array tasks continue after --no-wait submitters exit; poll products.
  deadline=$(( $(date +%s) + 20*3600 ))
  while true; do
    local missing=0
    day="${POST_START}"
    while [[ "${day}" -le "${POST_END}" ]]; do
      if ! day_post_complete "${day}"; then
        missing=$((missing + 1))
      fi
      day=$(date -d "${day} +1 day" +%Y%m%d)
    done
    echo "[wait-post] incomplete_days=${missing}/28 at $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    [[ "${missing}" -eq 0 ]] && break
    now=$(date +%s)
    [[ "${now}" -lt "${deadline}" ]] || die "postprocess wait timed out with ${missing} days incomplete"
    sleep 120
  done
  echo "STAGE_WAIT_POST_OK"
}

banner "February 2015 TM01 resume driver start"
echo "log=${LOG}"
echo "host=$(hostname) job=${SLURM_JOB_ID:-none} partition=${SLURM_JOB_PARTITION:-none}"

cd "${WORK_BASE}"
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

FT2_RUN="${CAWO_HINDCAST_RUN}"
FT2_OUT="${CAWO_OUTPUT}"
FT2_POST="${CAWO_POST}"
MODEL_BIN="${MODEL_BASE}/binaries/no_ramp_tides/coawstM"
CLS_PRIOR=20150131
RESUME_PRIOR=20150223
RERUN_START=20150224
RERUN_END=20150228
POST_START=20150201
POST_END=20150228
NEW_MD5="e9a23c3f6b13aaf26c5fdec8e8ade2b1"
POST_KICK_PIDS=()
df_gate

[[ -f "${MODEL_BIN}" ]] || die "missing patched binary ${MODEL_BIN}"
bin_md5=$(md5sum "${MODEL_BIN}" | awk '{print $1}')
[[ "${bin_md5}" == "${NEW_MD5}" ]] || die "model binary md5 ${bin_md5} != ${NEW_MD5}"

# ---------------------------------------------------------------------------
# Stage 0a: CLS-origin chain still present (Feb1 prior triad)
# ---------------------------------------------------------------------------
banner "STAGE triad: verify CLS-origin prior f${CLS_PRIOR}"
wrf_n=$(ls "${FT2_RUN}/f${CLS_PRIOR}/wrfrst_d01_2015-02-01_12:00:00_"* 2>/dev/null | wc -l)
swan_n=$(ls "${FT2_RUN}/f${CLS_PRIOR}/swan_rst.20150201.120000.dat"* 2>/dev/null | wc -l)
roms_rst="${FT2_OUT}/f${CLS_PRIOR}/cawo_g2.8.0_rst_${CLS_PRIOR}_12.nc"
[[ "${wrf_n}" -eq 5952 ]] || die "wrfrst count ${wrf_n} != 5952 under f${CLS_PRIOR}"
[[ "${swan_n}" -eq 672 ]] || die "swan_rst count ${swan_n} != 672 under f${CLS_PRIOR}"
[[ -f "${roms_rst}" ]] || die "missing ROMS rst ${roms_rst}"
echo "CLS-origin triad OK wrfrst=${wrf_n} swan=${swan_n} roms=${roms_rst}"

# ---------------------------------------------------------------------------
# Stage 0b: classify days — 01-23 must be post-only ready
# ---------------------------------------------------------------------------
banner "STAGE classify: 20150201-23 post-only; 24-28 rerun"
day=20150201
while [[ "${day}" -le 20150223 ]]; do
  day_complete "${day}" || die "day ${day}: incomplete ROMS rst (expected post-only ready)"
  his_fully_tm01 "${day}" || die "day ${day}: history missing full Pwave_bot (hybrid/pre-fix)"
  echo "POST_ONLY_OK ${day}"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "STAGE_CLASSIFY_OK"

# Pipeline: postprocess ready days immediately (overlaps setup + HDCAST 24-28)
kick_postprocess 20150201 20150223

# ---------------------------------------------------------------------------
# Stage 0c: resume triad at f20150223
# ---------------------------------------------------------------------------
banner "STAGE triad: verify resume prior f${RESUME_PRIOR}"
NEXT_DAY=20150224
wrf_n=$(ls "${FT2_RUN}/f${RESUME_PRIOR}/wrfrst_d01_2015-02-24_12:00:00_"* 2>/dev/null | wc -l)
swan_n=$(ls "${FT2_RUN}/f${RESUME_PRIOR}/swan_rst.${NEXT_DAY}.120000.dat"* 2>/dev/null | wc -l)
roms_rst="${FT2_OUT}/f${RESUME_PRIOR}/cawo_g2.8.0_rst_${RESUME_PRIOR}_12.nc"
[[ "${wrf_n}" -eq 5952 ]] || die "wrfrst count ${wrf_n} != 5952 under f${RESUME_PRIOR}"
[[ "${swan_n}" -eq 672 ]] || die "swan_rst count ${swan_n} != 672 under f${RESUME_PRIOR}"
day_complete "${RESUME_PRIOR}" || die "resume prior ${RESUME_PRIOR} missing full ROMS rst"
his_fully_tm01 "${RESUME_PRIOR}" || die "resume prior ${RESUME_PRIOR} history not fully TM01"
echo "resume triad OK wrfrst=${wrf_n} swan=${swan_n} roms=${roms_rst}"
echo "STAGE_TRIAD_OK"

# Refuse if HDCAST jobs already hold run dirs we will restage
banner "STAGE busy-check: no active HDCAST on f${RERUN_START}..f${RERUN_END}"
busy=$(squeue -u "${USER}" -h -o '%A %j %Z' 2>/dev/null \
  | awk '$3 ~ /\/f2015022[4-8]$/ {print}' || true)
if [[ -n "${busy}" ]]; then
  echo "${busy}"
  die "active jobs on rerun days — wait/scancel before resume (avoids Text file busy)"
fi
echo "BUSY_CHECK_OK"

# ---------------------------------------------------------------------------
# Stage 1: setup 20150224-28 only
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
  script="${run}/slurm_run_cawo_3way_hdcst.bash"
  [[ -f "${script}" ]] || die "missing ${script}"
  if ! grep -q 'nodelist=mdc\[372-557\]' "${script}"; then
    python3 - "${script}" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
text = p.read_text()
needle = "#SBATCH --partition=HDCAST\n"
line = "#SBATCH --nodelist=mdc[372-557]  # HPC racks 5-6 (iswr4+iswr5)\n"
if needle not in text:
    raise SystemExit(f"partition line missing in {p}")
if "nodelist=mdc[372-557]" not in text:
    p.write_text(text.replace(needle, needle + line, 1))
    print("nodelist injected", p)
else:
    print("nodelist ok", p)
PY
  else
    echo "nodelist ok ${day}"
  fi
  day=$(date -d "${day} +1 day" +%Y%m%d)
done

python3 - <<'PY'
from datetime import datetime, timedelta
from pathlib import Path
import hashlib
import os

root = Path(os.environ["CAWO_HINDCAST_RUN"])
out = Path(os.environ["CAWO_OUTPUT"])
new_md5 = "e9a23c3f6b13aaf26c5fdec8e8ade2b1"
day = datetime(2015, 2, 24)
end = datetime(2015, 2, 28)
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
    rst = "RST_INNAME                          = '../f{yest}/wrfrst_d<domain>_<date>',".format(yest=yest)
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
    print(tag, "OK" if not bad else "FAIL " + ",".join(bad))
    if bad:
        raise SystemExit(1)
    day += timedelta(days=1)
print("STAGED_OK")
PY
echo "STAGE_SETUP_OK"
df_gate

# Clear hybrid/pre-fix outputs for days we will rewrite (keep run staging)
banner "STAGE clear-outputs: remove hybrid/pre-fix raw for ${RERUN_START}..${RERUN_END}"
day="${RERUN_START}"
while [[ "${day}" -le "${RERUN_END}" ]]; do
  out_dir="${FT2_OUT}/f${day}"
  mkdir -p "${out_dir}"
  if compgen -G "${out_dir}/cawo_g2.8.0_*" > /dev/null; then
    bak="${out_dir}.pre_tm01_resume_${STAMP}"
    echo "backing up ${out_dir} -> ${bak}"
    mv "${out_dir}" "${bak}"
    mkdir -p "${out_dir}"
  fi
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "CLEAR_OUTPUTS_OK"

# ---------------------------------------------------------------------------
# Stage 2: submit HDCAST one day at a time; kick postprocess as each finishes
# ---------------------------------------------------------------------------
banner "STAGE submit+post pipeline: ${RERUN_START}..${RERUN_END} (post overlaps next day)"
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
  # Raw ready → postprocess this day while (loop) starts the next hindcast day
  kick_postprocess "${day}" "${day}"
  df_gate
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "STAGE_SUBMIT_OK"

# ---------------------------------------------------------------------------
# Stage 3: wait for all kicked postprocess arrays to finish writing products
# ---------------------------------------------------------------------------
wait_all_postprocess
echo "STAGE_POSTPROCESS_OK"

# ---------------------------------------------------------------------------
# Stage 4: verification (reported claim level)
# ---------------------------------------------------------------------------
banner "STAGE verify: Pwave_bot + ocean2d mean period for Feb 2015"
python3 - <<'PY'
from datetime import datetime, timedelta
from pathlib import Path
import os

out = Path(os.environ["CAWO_OUTPUT"])
post = Path(os.environ["CAWO_POST"])
day = datetime(2015, 2, 1)
end = datetime(2015, 2, 28)
total_ocean2d = 0
while day <= end:
    tag = day.strftime("%Y%m%d")
    his = sorted((out / f"f{tag}").glob("cawo_g2.8.0_his_*_12_*.nc"))
    o2d = sorted((post / "ocean2d" / f"f{tag}").glob("*.nc"))
    total_ocean2d += len(o2d)
    print(tag, f"his={len(his)} ocean2d={len(o2d)}")
    if len(his) < 24:
        raise SystemExit(f"{tag}: only {len(his)} history files")
    if len(o2d) != 8:
        raise SystemExit(f"{tag}: ocean2d count {len(o2d)} != 8")
    day += timedelta(days=1)
print("ocean2d_total", total_ocean2d)
PY

for tag in 20150201 20150214 20150223 20150224 20150228; do
  his=$(ls "${FT2_OUT}/f${tag}"/cawo_g2.8.0_his_*_12_00002.nc)
  his_last=$(ls "${FT2_OUT}/f${tag}"/cawo_g2.8.0_his_*_12_00025.nc)
  nc_has_pwave_bot "${his}" || die "Pwave_bot missing in ${his}"
  nc_has_pwave_bot "${his_last}" || die "Pwave_bot missing in ${his_last}"
  echo "Pwave_bot OK ${tag}"
  o2d=$(ls "${FT2_POST}/ocean2d/f${tag}"/*.nc | head -n 1)
  o2d_hdr=$(ncdump -h "${o2d}" 2>/dev/null) || die "ncdump failed on ${o2d}"
  [[ "${o2d_hdr}" == *"sea_surface_wave_mean_period"* ]] \
    || die "sea_surface_wave_mean_period missing in ${o2d}"
  echo "sea_surface_wave_mean_period OK ${tag}"
done

for prod in ocean3d wrf2d wrf3d; do
  n=$(ls -1d "${FT2_POST}/${prod}"/f201502* 2>/dev/null | wc -l)
  [[ "${n}" -eq 28 ]] || die "${prod}: expected 28 day dirs, found ${n}"
  echo "${prod} day_dirs=28 OK"
done

echo "STAGE_VERIFY_OK"
echo "FEB2015_TM01_RESUME_OK"
banner "February 2015 TM01 resume driver finished"
